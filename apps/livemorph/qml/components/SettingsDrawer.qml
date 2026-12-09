import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Dialogs
import LiveMorph

/**
 * SettingsDrawer — Electron structure (Settings-CtJipCay reference):
 *   Nav: STUDIO (General/Camera/Stream/Recording) · ACCOUNT (Account) ·
 *        About pinned to the bottom
 *   Billing merged INTO Account (no separate Billing tab).
 *   Every row: title + description. Electron copy.
 *   Qt extras (kept improvements) tucked into About ▸ Developer.
 */
Item {
    id: root

    property bool open: false
    property string activeTab: "general"
    property string copiedFlash: ""

    anchors.fill: parent
    visible: open
    z: Theme.zDrawer



    function tabTitle() {
        switch (activeTab) {
        case "camera": return qsTr("Camera")
        case "stream": return qsTr("Stream output")
        case "recording": return qsTr("Recording")
        case "account": return qsTr("Account and billing")
        case "about": return qsTr("About LiveMorph")
        default: return qsTr("General")
        }
    }

    function pickTab(t) {
        if (t !== "account")
            decartKeyField.text = ""
        activeTab = t
        contentFlick.contentY = 0 // always land at the top of the new tab
        enginePopup.close()
        langPopup.close()
        devPopup.close()
        refreshFirstSwapDone() // the first swap may have completed while closed
    }

    // Config.value() has no NOTIFY — cache and refresh on open / on demand
    property bool firstSwapDone: false
    function firstSwapDoneCheck() {
        return root.firstSwapDone
    }
    function refreshFirstSwapDone() {
        var v = Config.value("session/firstSwapDone", false)
        firstSwapDone = (v === true || v === "true")
    }
    onOpenChanged: {
        if (open) {
            refreshFirstSwapDone()
        } else {
            // Never retain an unsubmitted permanent credential in QML state.
            decartKeyField.text = ""
            // Closing the drawer must also close any open dropdown — each
            // popup's onClosed unregisters it from the App modal stack.
            enginePopup.close()
            langPopup.close()
            devPopup.close()
        }
    }
    Component.onCompleted: refreshFirstSwapDone()

    // The first swap can complete while this drawer is open (InputPiP writes
    // session/firstSwapDone with no NOTIFY) — poll briefly while open so the
    // PiP "first-run override" label/help never goes stale.
    Timer {
        interval: 1000
        repeat: true
        running: root.open
        onTriggered: root.refreshFirstSwapDone()
    }

    // ── Field validation helpers (mirror ConfigManager's C++ rules) ──
    // API base URL: origin-only http(s), no userinfo/query/fragment/path.
    function isValidApiBaseUrl(t) {
        var v = String(t || "").trim()
        if (!v.length || /\s/.test(v))
            return false
        if (v.indexOf("://") < 0)
            v = "http://" + v
        var m = v.match(/^(https?):\/\/([^/?#@]+)([/?#][^\s]*)?$/i)
        if (!m)
            return false
        var host = m[2]
        if (host.indexOf("@") >= 0)
            return false
        if (!/^[A-Za-z0-9.-]+(:\d{1,5})?$/.test(host))
            return false
        var rest = m[3] || ""
        if (rest.length && rest !== "/")
            return false // path / query / fragment are rejected (origin only)
        return true
    }
    function isValidModelId(t) {
        return /^[A-Za-z0-9._-]{1,64}$/.test(String(t || "").trim())
    }
    function isValidStreamPort(t) {
        var v = String(t || "").trim()
        if (!/^\d{1,5}$/.test(v))
            return false
        var p = parseInt(v, 10)
        return p >= 1024 && p <= 65535
    }

    function saveDecartKey() {
        // The input is necessarily transient QML state while the user types.
        // Config exposes no getter; clear the field immediately after the
        // one-way SecureStore handoff whether persistence succeeds or fails.
        const candidate = decartKeyField.text
        if (candidate.trim().length === 0) {
            decartKeyField.text = ""
            App.notify(qsTr("Enter a non-empty Decart API key before saving"), "warning")
            return
        }
        const saved = Config.saveCustomDecartKey(candidate)
        decartKeyField.text = ""
        if (saved)
            App.notify(qsTr("Decart API key saved securely. Direct mode remains off until you enable it."), "success")
        else
            App.notify(qsTr("The Decart API key could not be saved securely. No key was changed."), "error")
    }

    function clearDecartKey() {
        decartKeyField.text = ""
        const cleared = Config.clearCustomDecartKey()
        if (cleared)
            App.notify(qsTr("Custom Decart key cleared. Normal backend-billed mode is active."), "success")
        else
            App.notify(qsTr("Direct mode was disabled, but the saved key could not be removed. Try again."), "error")
    }

    // ── Dropdown popups join the App modal stack ──
    // While a popup is open, App.openModals > 0, so the window-level Escape
    // shortcut routes to App.requestModalEscape() → modalEscapeRequested(id)
    // and ONLY the topmost popup closes — never the whole drawer.
    function popupEscape(id) {
        if (enginePopup.visible && id === enginePopup.popupId)
            enginePopup.close()
        else if (langPopup.visible && id === langPopup.popupId)
            langPopup.close()
        else if (devPopup.visible && id === devPopup.popupId)
            devPopup.close()
    }
    Connections {
        target: App
        function onModalEscapeRequested(id) { root.popupEscape(id) }
    }

    // ── Scrim ──────────────────────────────────────────────────────────
    Rectangle {
        anchors.fill: parent
        color: Colors.overlayScrim // bg-black/60
        opacity: root.open ? 1 : 0
        MouseArea { anchors.fill: parent; onClicked: root.open = false }
    }

    // Dropdown catcher: popups use CloseOnEscape only, so an outside press is
    // consumed here (race-free). Popup option clicks live in the window overlay
    // above this layer and are unaffected.
    MouseArea {
        anchors.fill: parent
        z: Theme.zCatcher
        visible: root.open && (enginePopup.visible || langPopup.visible || devPopup.visible)
        onPressed: {
            enginePopup.close()
            langPopup.close()
            devPopup.close()
        }
    }

    // ── Drawer panel ──────────────────────────────────────────────────
    Rectangle {
        id: drawer
        width: Math.min(Theme.settingsDrawerWidth, root.width * 0.94)
        height: parent.height
        // Binding-driven: tracks window width even while open (resize-safe)
        x: open ? root.width - width : root.width
        y: 0
        color: Colors.surfaceOverlay // panel-drawer

        Honeycomb {
            anchors.fill: parent
            cellSize: Theme.honeycombCell
            lineColor: Colors.honeycombLineFaint
            opacity: 0.16
        }

        // Panel hairline — solid white rule with hex ticks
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
        Rectangle { anchors.left: parent.left; anchors.top: parent.top; anchors.bottom: parent.bottom; width: 1; color: Colors.surfaceBorder }

        // Hex-tech corner frame (signature motif on drawer panels)
        CornerTicks {
            anchors.fill: parent
            inset: 6
            tickSize: 8
            thickness: 1
            color: Colors.accent30
            z: Theme.zLocal1
        }

        // Deterministic anchors scaffold (a ColumnLayout here produced a
        // 140px-wide body — Layout.fillWidth ignored — leaving the content
        // Flickable 0×0 and every settings tab blank).
        Item {
            anchors.fill: parent

            // Header
            Rectangle {
                anchors.top: parent.top
                anchors.left: parent.left
                anchors.right: parent.right
                height: Theme.drawerHeaderHeight
                color: Colors.surfaceRaised
                Rectangle { anchors.left: parent.left; anchors.right: parent.right; anchors.bottom: parent.bottom; height: 1; color: Colors.surfaceBorder }
                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: Theme.padSection
                    anchors.rightMargin: Theme.spacingSm
                    spacing: Theme.gapCard
                    HexBadge {
                        size: 30
                        iconName: "settings"
                        iconSize: 15
                        lineWidth: 1
                        lineColor: Colors.accent30
                        fillColor: Colors.accent12
                        iconColor: Colors.accentHover
                    }
                    Column {
                        Layout.fillWidth: true
                        spacing: 2
                        Text {
                            text: qsTr("Settings")
                            color: Colors.textPrimary
                            font.pixelSize: Theme.fontTitle.pixelSize
                            font.weight: Font.Bold
                        }
                        Text {
                            text: qsTr("STUDIO CONFIGURATION")
                            color: Colors.textMuted
                            font.family: Theme.fontMicro.family; font.pixelSize: Theme.fontMicro.pixelSize
                            font.letterSpacing: 1
                        }
                    }
                    IconButton {
                        name: "help-circle"
                        iconSize: 15
                        width: 30; height: 30
                        radius: Theme.radiusXs
                        hoverColor: Colors.overlay50
                        onClicked: {
                            root.open = false
                            App.openHelp()
                        }
                        Tooltip {
                            anchors.top: parent.bottom
                            anchors.topMargin: 6
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: qsTr("Help")
                            shown: parent.hovered
                        }
                    }
                    IconButton {
                        name: "x"
                        accessibleName: qsTr("Close")
                        iconSize: 14
                        emphasis: true
                        width: 30; height: 30
                        radius: Theme.radiusXs
                        hoverColor: Colors.overlay50
                        onClicked: root.open = false
                    }
                }
            }

            // Body: nav + content (anchored, not layouted)
            Item {
                anchors.top: parent.top
                anchors.topMargin: Theme.drawerHeaderHeight
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom

                // ── Nav column ────────────────────────────────────────
                Rectangle {
                    id: navCol
                    anchors.left: parent.left
                    anchors.top: parent.top
                    anchors.bottom: parent.bottom
                    width: 168
                    color: Colors.base40 // bg-surface-base/40
                    Rectangle { anchors.right: parent.right; anchors.top: parent.top; anchors.bottom: parent.bottom; width: 1; color: Colors.surfaceBorderSubtle }

                    ColumnLayout {
                        anchors.fill: parent
                        anchors.leftMargin: Theme.spacingSm
                        anchors.rightMargin: Theme.spacingSm
                        anchors.topMargin: Theme.spacingMd
                        anchors.bottomMargin: Theme.spacingMd
                        spacing: 14

                                                SectionHeader {
                            text: qsTr("STUDIO");
                            Layout.fillWidth: true;
                            Layout.leftMargin: Theme.gapCard
                            Layout.bottomMargin: 2
                        }

                        ColumnLayout {
                            spacing: 2 // gap-0.5 within group (Electron)
                        Repeater {
                            model: [
                                { id: "general",   label: qsTr("General"),   icon: "settings" },
                                { id: "camera",    label: qsTr("Camera"),    icon: "video" },
                                { id: "stream",    label: qsTr("Stream"),    icon: "radio" },
                                { id: "recording", label: qsTr("Recording"), icon: "circle-dot" }
                            ]
                            delegate: Rectangle {
                                required property var modelData
                                readonly property bool active: root.activeTab === modelData.id
                                activeFocusOnTab: true
                                Accessible.role: Accessible.Button
                                Accessible.name: modelData.label
                                Keys.onReturnPressed: root.pickTab(modelData.id)
                                Keys.onSpacePressed: root.pickTab(modelData.id)
                                FocusRing { shown: parent.activeFocus; ringRadius: Theme.radiusMd }
                                Layout.fillWidth: true
                                height: 34
                                radius: Theme.radiusMd
                                color: active ? Colors.surfaceOverlay
                                     : navMa.containsMouse ? Colors.overlay30
                                     : Colors.transparent
                                border.width: active ? 1 : 0
                                border.color: Colors.accent30

                                // Active accent bar
                                Rectangle {
                                    visible: active
                                    anchors.left: parent.left
                                    anchors.top: parent.top
                                    anchors.bottom: parent.bottom
                                    anchors.margins: Theme.spacingXs
                                    width: 2
                                    radius: Theme.radiusHairline
                                    color: Colors.accent
                                }

                                RowLayout {
                                    anchors.fill: parent
                                    anchors.leftMargin: Theme.spacingMd
                                    spacing: Theme.gapCard
                                    Icon {
                                        name: modelData.icon
                                        size: 15
                                        color: active ? Colors.accentHover
                                             : Colors.textMuted60
                                    }
                                    Text {
                                        text: modelData.label
                                        color: active ? Colors.textPrimary : Colors.textSecondary
                                        font.pixelSize: Theme.fontMono.pixelSize
                                        font.weight: active ? Font.Bold : Font.Normal
                                        Layout.fillWidth: true
                                        elide: Text.ElideRight
                                    }
                                }

                                MouseArea {
                                    id: navMa
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: root.pickTab(modelData.id)
                                }
                            }
                        }

                        ColumnLayout {
                            spacing: 2
                                                SectionHeader {
                            text: qsTr("ACCOUNT");
                            Layout.fillWidth: true;
                            Layout.leftMargin: Theme.gapCard
                            Layout.bottomMargin: 2
                        }

                        Rectangle {
                            readonly property bool active: root.activeTab === "account"
                            activeFocusOnTab: true
                            Accessible.role: Accessible.Button
                            Accessible.name: qsTr("Account")
                            Keys.onReturnPressed: root.pickTab("account")
                            Keys.onSpacePressed: root.pickTab("account")
                            FocusRing { shown: parent.activeFocus; ringRadius: Theme.radiusMd }
                            Layout.fillWidth: true
                            height: 34
                            radius: Theme.radiusMd
                            color: active ? Colors.surfaceOverlay : (acctMa.containsMouse ? Colors.overlay30 : Colors.transparent)
                            border.width: active ? 1 : 0
                            border.color: Colors.accent30
                            Rectangle {
                                visible: active
                                anchors.left: parent.left
                                anchors.top: parent.top
                                anchors.bottom: parent.bottom
                                anchors.margins: Theme.spacingXs
                                width: 2; radius: Theme.radiusHairline
                                color: Colors.accent
                            }
                            RowLayout {
                                anchors.fill: parent
                                anchors.leftMargin: Theme.spacingMd
                                spacing: Theme.gapCard
                                Icon { name: "credit-card"; size: 15; color: active ? Colors.accentHover : Colors.textMuted }
                                Text {
                                    text: qsTr("Account")
                                    color: active ? Colors.textPrimary : Colors.textSecondary
                                    font.pixelSize: Theme.fontMono.pixelSize
                                    font.weight: active ? Font.Bold : Font.Normal
                                    Layout.fillWidth: true
                                    elide: Text.ElideRight
                                }
                            }
                            MouseArea {
                                id: acctMa
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.pickTab("account")
                            }
                        }

                        }

                        Item { Layout.fillHeight: true }

                        // About pinned to bottom (Electron: mt-auto pt-3 border-t)
                        Rectangle {
                            readonly property bool active: root.activeTab === "about"
                            activeFocusOnTab: true
                            Accessible.role: Accessible.Button
                            Accessible.name: qsTr("About")
                            Keys.onReturnPressed: root.pickTab("about")
                            Keys.onSpacePressed: root.pickTab("about")
                            FocusRing { shown: parent.activeFocus; ringRadius: Theme.radiusMd }
                            Layout.fillWidth: true
                            Layout.topMargin: Theme.spacingMd
                            height: 34
                            radius: Theme.radiusMd
                            color: active ? Colors.surfaceOverlay : (aboutMa.containsMouse ? Colors.overlay30 : Colors.transparent)
                            border.width: active ? 1 : 0
                            border.color: Colors.accent30
                            Rectangle {
                                visible: active
                                anchors.left: parent.left
                                anchors.top: parent.top
                                anchors.bottom: parent.bottom
                                anchors.margins: Theme.spacingXs
                                width: 2; radius: Theme.radiusHairline
                                color: Colors.accent
                            }
                            RowLayout {
                                anchors.fill: parent
                                anchors.leftMargin: Theme.spacingMd
                                spacing: Theme.gapCard
                                Icon { name: "info"; size: 15; color: active ? Colors.accentHover : Colors.textMuted }
                                Text {
                                    text: qsTr("About")
                                    color: active ? Colors.textPrimary : Colors.textSecondary
                                    font.pixelSize: Theme.fontMono.pixelSize
                                    font.weight: active ? Font.Bold : Font.Normal
                                    Layout.fillWidth: true
                                    elide: Text.ElideRight
                                }
                            }
                            MouseArea {
                                id: aboutMa
                                anchors.fill: parent
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: root.pickTab("about")
                            }
                        }
                    }
                }
                }

                // ── Content ───────────────────────────────────────────
                Flickable {
                    id: contentFlick
                    anchors.left: navCol.right
                    anchors.top: parent.top
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    contentHeight: contentCard.height + 24
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds
                    ScrollBar.vertical: StyledScrollBar { thin: true }
                    onMovingChanged: if (moving) { enginePopup.close(); langPopup.close(); devPopup.close() }

                    // Unified content card behind whichever tab is active
                    Item {
                        id: contentCard
                        width: parent.width - 32
                        x: 16
                        height: contentCol.implicitHeight + 40

                        Rectangle {
                            anchors.fill: parent
                            radius: Theme.radiusLg
                            clip: true
                            color: Colors.surfaceRaised
                            border.color: Colors.surfaceBorder
                            border.width: 1
                            Rectangle {
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.top: parent.top
                                height: 1
                                color: Colors.insetHighlightSoft
                            }
                        }

                        ColumnLayout {
                        id: contentCol
                        anchors.fill: parent
                        anchors.margins: Theme.padSection
                        spacing: 0

                        Column {
                            Layout.fillWidth: true
                            Layout.bottomMargin: 24
                            spacing: 4
                            Text {
                                text: qsTr("CONTROL PANEL / %1").arg(root.activeTab.toUpperCase())
                                color: Colors.textMuted
                                font.family: Theme.fontMicro.family; font.pixelSize: Theme.fontMicro.pixelSize
                                font.letterSpacing: 1
                            }
                            Text {
                                width: parent.width
                                text: root.tabTitle()
                                color: Colors.textPrimary
                                font.family: Theme.fontHeadline.family; font.pixelSize: Theme.fontHeadline.pixelSize; font.weight: Theme.fontHeadline.weight
                                font.letterSpacing: -0.5
                                wrapMode: Text.WordWrap
                            }
                        }

                        // ════════════════════════ GENERAL ═══════════════════════
                        ColumnLayout {
                            visible: root.activeTab === "general"
                            Layout.fillWidth: true
                            spacing: 0

                            // SWAP ENGINE
                                                        SectionHeader {
                                text: qsTr("SWAP ENGINE");
                                Layout.fillWidth: true;
                                Layout.bottomMargin: Theme.gapCard
                            }
                            Rectangle {
                                id: engineBox
                                Layout.fillWidth: true
                                height: 46
                                radius: Theme.radiusMd
                                activeFocusOnTab: true
                                Accessible.role: Accessible.Button
                                Accessible.name: qsTr("Swap engine")
                                Keys.onReturnPressed: enginePopup.visible ? enginePopup.close() : enginePopup.open()
                                Keys.onSpacePressed: enginePopup.visible ? enginePopup.close() : enginePopup.open()
                                FocusRing { shown: parent.activeFocus; ringRadius: Theme.radiusMd }
                                color: enginePopup.visible ? Colors.surfaceFocus
                                     : engSelMa.containsMouse ? Colors.surfaceRaised
                                     : Colors.surfaceBase
                                border.color: enginePopup.visible ? Colors.accent40
                                             : engSelMa.containsMouse ? Colors.surfaceBorderStrong
                                             : Colors.surfaceBorder
                                border.width: 1

                                RowLayout {
                                    anchors.fill: parent
                                    anchors.leftMargin: Theme.gapCard
                                    anchors.rightMargin: Theme.spacingMd
                                    spacing: Theme.gapCard
                                    Rectangle {
                                        width: 26; height: 26
                                        radius: Theme.radiusSm
                                        color: Colors.overlay40
                                        border.color: Colors.surfaceBorderSubtle
                                        border.width: 1
                                        Icon { anchors.centerIn: parent; name: "gauge"; size: 13; color: Colors.textMuted }
                                    }
                                    Text {
                                        text: App.swapTier === "hd" ? qsTr("HD") : qsTr("Standard")
                                        color: Colors.textPrimary
                                        font.pixelSize: Theme.fontMono.pixelSize
                                        font.weight: Font.Bold
                                        Layout.fillWidth: true
                                    }
                                    Icon {
                                        name: "chevron-down"
                                        size: 14
                                        color: enginePopup.visible ? Colors.accentHover : Colors.textMuted
                                        rotation: enginePopup.visible ? 180 : 0
                                    }
                                }
                                MouseArea {
                                    id: engSelMa
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: enginePopup.visible ? enginePopup.close() : enginePopup.open()
                                }

                                Popup {
                                    id: enginePopup
                                    property string popupId: "settings-engine-popup"
                                    y: parent.height + 6
                                    x: 0
                                    width: 320
                                    // Count-based height: ColumnLayout+Repeater implicitHeight is 0.
                                    height: 2 * 40 + 2 + 16
                                    padding: Theme.spacingSm
                                    closePolicy: Popup.CloseOnEscape
                                    onOpened: {
                                        App.modalOpened(popupId)
                                        Qt.callLater(function () {
                                            var it = engRepeater.itemAt(App.swapTier === "hd" ? 1 : 0)
                                            if (it) it.forceActiveFocus()
                                        })
                                    }
                                    onClosed: App.modalClosed(popupId)
                                    Component.onDestruction: App.modalClosed(popupId)
                                    background: Rectangle {
                                        color: Colors.surfaceOverlay
                                        border.color: Colors.surfaceBorder
                                        radius: Theme.radiusMd
                                        border.width: 1
                                        clip: true
                                        Honeycomb {
                                            anchors.fill: parent
                                            cellSize: Theme.honeycombCell
                                            lineColor: Colors.honeycombLineFaint
                                            opacity: 0.5
                                        }
                                        Rectangle {
                                            anchors.left: parent.left
                                            anchors.right: parent.right
                                            anchors.top: parent.top
                                            height: 1
                                            color: Colors.insetHighlightSoft
                                            z: Theme.zLocal1
                                        }
                                        CornerTicks {
                                            anchors.fill: parent
                                            inset: 5
                                            tickSize: 7
                                            thickness: 1
                                            color: Colors.accent30
                                            z: Theme.zLocal1
                                        }
                                    }
                                    ColumnLayout {
                                        id: engCol
                                        anchors.fill: parent
                                        spacing: 2
                                        Repeater {
                                            id: engRepeater
                                            model: [
                                                { label: qsTr("Standard"), value: "standard", hint: qsTr("%1 credits/sec · works on most networks").arg(Backend.creditsPerSecond.toFixed(0)) },
                                                { label: qsTr("HD"), value: "hd", hint: qsTr("Smooth 30fps · %1 credits/sec · needs Starter plan or higher").arg((Backend.creditsPerSecond * Math.max(1, Backend.hdMultiplier)).toFixed(0)) }
                                            ]
                                            delegate: Rectangle {
                                                required property var modelData
                                                required property int index
                                                readonly property bool sel: App.swapTier === modelData.value
                                                // HD gate is authoritative via App.hdAvailable (server
                                                // HD ladder AND paid tier — fail closed).
                                                readonly property bool locked: modelData.value === "hd" && !App.hdAvailable
                                                activeFocusOnTab: true
                                                Accessible.role: Accessible.Button
                                                Accessible.name: modelData.label
                                                Keys.onReturnPressed: engMa.clicked(null)
                                                Keys.onSpacePressed: engMa.clicked(null)
                                                Keys.onUpPressed: { var p = engRepeater.itemAt(index - 1); if (p) p.forceActiveFocus() }
                                                Keys.onDownPressed: { var n = engRepeater.itemAt(index + 1); if (n) n.forceActiveFocus() }
                                                Layout.fillWidth: true
                                                height: 40
                                                opacity: locked ? 0.45 : 1
                                                radius: Theme.radiusSm
                                                color: engMa.containsMouse ? Colors.surfaceHover : (sel ? Colors.accent10 : Colors.transparent)
                                                border.width: sel ? 1 : 0
                                                border.color: Colors.accent30
                                                ColumnLayout {
                                                    anchors.fill: parent
                                                    anchors.leftMargin: Theme.gapCard
                                                    anchors.rightMargin: Theme.gapCard
                                                    spacing: 1
                                                    RowLayout {
                                                        Layout.fillWidth: true
                                                        Text {
                                                            text: modelData.label
                                                            color: sel ? Colors.textPrimary : Colors.textSecondary
                                                            font.pixelSize: Theme.fontMono.pixelSize
                                                            font.weight: sel ? Font.Bold : Font.Normal
                                                            Layout.fillWidth: true
                                                        }
                                                        Icon {
                                                            visible: sel
                                                            name: "check"
                                                            size: 13
                                                            emphasis: true
                                                            color: Colors.accentHover
                                                        }
                                                    }
                                                    Text {
                                                        text: modelData.hint
                                                        color: Colors.textMuted
                                                        font.pixelSize: Theme.fontMonoTiny.pixelSize
                                                        elide: Text.ElideRight
                                                        Layout.fillWidth: true
                                                    }
                                                }
                                                MouseArea {
                                                    id: engMa
                                                    anchors.fill: parent
                                                    hoverEnabled: true
                                                    cursorShape: Qt.PointingHandCursor
                                                    onClicked: {
                                                        if (modelData.value === "hd" && !App.hdAvailable) {
                                                            App.notify(qsTr("HD requires a Starter plan or higher"), "warning")
                                                            return
                                                        }
                                                        App.swapTier = modelData.value
                                                        enginePopup.close()
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                            Text {
                                // HD burns at the server-advertised HD multiplier, not the standard rate.
                                text: qsTr("Standard is watermark-free at %1 credits/sec. HD adds smooth 30fps at %2 credits/sec. Switch any time between swaps.")
                                          .arg(Backend.creditsPerSecond.toFixed(0))
                                          .arg((Backend.creditsPerSecond * Math.max(1, Backend.hdMultiplier)).toFixed(0))
                                color: Colors.textMuted
                                font.pixelSize: Theme.fontLabel.pixelSize
                                wrapMode: Text.WordWrap
                                Layout.fillWidth: true
                                Layout.topMargin: Theme.spacingSm
                                Layout.bottomMargin: Theme.padSection
                            }


                            // DISPLAY
                                                        SectionHeader {
                                text: qsTr("DISPLAY");
                                Layout.fillWidth: true;
                                Layout.bottomMargin: Theme.gapCard
                            }
                            Text {
                                text: qsTr("Input camera PIP")
                                color: Colors.textPrimary
                                font.pixelSize: Theme.fontMono.pixelSize
                                font.weight: Font.Bold
                            }
                            // Electron: one bordered pill group (p-0.5, rounded-full),
                            // borderless options, selected = solid accent.
                            // (The first-run override only forces the VALUE, not
                            // the control state — see the note below.)
                            // Rendered with the shared SegmentedControl (equalWidths)
                            // so every pill group in the app shares one component.
                            SegmentedControl {
                                Layout.fillWidth: true
                                Layout.topMargin: Theme.spacingSm
                                equalWidths: true
                                model: [
                                    { label: qsTr("Always show"), value: "always" },
                                    { label: qsTr("Only while swapping"), value: "whileSwapping" },
                                    { label: qsTr("Never"), value: "never" }
                                ]
                                currentValue: Config.pipVisibility
                                onActivated: (v) => { Config.pipVisibility = v }
                            }
                            Text {
                                visible: !root.firstSwapDoneCheck()
                                text: qsTr("First-run override active")
                                color: Colors.accent70
                                font.pixelSize: Theme.fontMicro.pixelSize
                                font.family: Theme.fontMono.family
                                font.capitalization: Font.AllUppercase
                                font.letterSpacing: Theme.trackingEyebrow
                                Layout.topMargin: Theme.spacingXs
                            }
                            Text {
                                // Electron: per-option help, 10px
                                text: {
                                    const v = Config.pipVisibility
                                    if (!root.firstSwapDoneCheck())
                                        return qsTr("PiP forced visible until your first successful swap so you can verify your camera.")
                                    if (v === "always") return qsTr("Visible during live and after stop.")
                                    if (v === "whileSwapping") return qsTr("Hidden once you stop. Default.")
                                    return qsTr("Hidden during live and after stop.")
                                }
                                color: Colors.textMuted
                                font.pixelSize: Theme.fontMonoTiny.pixelSize
                                wrapMode: Text.WordWrap
                                Layout.fillWidth: true
                                Layout.topMargin: Theme.spacingSm
                                Layout.bottomMargin: Theme.padSection
                            }

                            ToggleRow {
                                title: qsTr("Show camera before swap")
                                desc: qsTr("Show your real camera in the stage before the swap starts.")
                                checked: Config.showCameraBeforeSwap
                                onToggled: (v) => Config.showCameraBeforeSwap = v
                                Layout.bottomMargin: Theme.padSection
                            }

                            // NOTIFICATIONS
                                                        SectionHeader {
                                text: qsTr("NOTIFICATIONS");
                                Layout.fillWidth: true;
                                Layout.bottomMargin: Theme.gapCard
                            }
                            ToggleRow {
                                title: qsTr("Desktop notifications")
                                desc: qsTr("OS-level notifications for saves, payments and stream events.")
                                checked: Config.desktopNotifications
                                onToggled: (v) => Config.desktopNotifications = v
                                Layout.bottomMargin: 14
                            }
                            ToggleRow {
                                title: qsTr("Product news & offers")
                                desc: qsTr("Occasional product updates and credit promotions.")
                                checked: Config.productNotifications
                                onToggled: (v) => Config.productNotifications = v
                                Layout.bottomMargin: Theme.padSection
                            }

                            // LANGUAGE
                                                        SectionHeader {
                                text: qsTr("LANGUAGE");
                                Layout.fillWidth: true;
                                Layout.bottomMargin: Theme.gapCard
                            }
                            Rectangle {
                                id: langBox
                                Layout.fillWidth: true
                                height: 46
                                radius: Theme.radiusMd
                                activeFocusOnTab: true
                                Accessible.role: Accessible.Button
                                Accessible.name: qsTr("Language")
                                Keys.onReturnPressed: langPopup.visible ? langPopup.close() : langPopup.open()
                                Keys.onSpacePressed: langPopup.visible ? langPopup.close() : langPopup.open()
                                FocusRing { shown: parent.activeFocus; ringRadius: Theme.radiusMd }
                                color: langPopup.visible ? Colors.surfaceFocus
                                     : langSelMa.containsMouse ? Colors.surfaceRaised
                                     : Colors.surfaceBase
                                border.color: langPopup.visible ? Colors.accent40
                                             : langSelMa.containsMouse ? Colors.surfaceBorderStrong
                                             : Colors.surfaceBorder
                                border.width: 1
                                RowLayout {
                                    anchors.fill: parent
                                    anchors.leftMargin: Theme.gapCard
                                    anchors.rightMargin: Theme.spacingMd
                                    spacing: Theme.gapCard
                                    Rectangle {
                                        width: 26; height: 26
                                        radius: Theme.radiusSm
                                        color: Colors.overlay40
                                        border.color: Colors.surfaceBorderSubtle
                                        border.width: 1
                                        Icon { anchors.centerIn: parent; name: "globe"; size: 13; color: Colors.textMuted }
                                    }
                                    Text {
                                        text: I18n.languageDisplayName(I18n.language)
                                        color: Colors.textPrimary
                                        font.pixelSize: Theme.fontMono.pixelSize
                                        font.weight: Font.Bold
                                        Layout.fillWidth: true
                                    }
                                    Icon {
                                        name: "chevron-down"
                                        size: 14
                                        color: langPopup.visible ? Colors.accentHover : Colors.textMuted
                                        rotation: langPopup.visible ? 180 : 0
                                    }
                                }
                                MouseArea {
                                    id: langSelMa
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: langPopup.visible ? langPopup.close() : langPopup.open()
                                }

                                Popup {
                                    id: langPopup
                                    property string popupId: "settings-lang-popup"
                                    y: -height - 6 // open upward so a long list never overflows the drawer bottom
                                    x: 0
                                    width: 240
                                    height: Math.min(240, Math.max(1, I18n.availableLanguages.length) * 34
                                                     + Math.max(0, I18n.availableLanguages.length - 1) * 2 + 16)
                                    padding: Theme.spacingSm
                                    closePolicy: Popup.CloseOnEscape
                                    onOpened: {
                                        App.modalOpened(popupId)
                                        Qt.callLater(function () {
                                            var i = I18n.availableLanguages.indexOf(I18n.language)
                                            var it = langRepeater.itemAt(i >= 0 ? i : 0)
                                            if (it) it.forceActiveFocus()
                                        })
                                    }
                                    onClosed: App.modalClosed(popupId)
                                    Component.onDestruction: App.modalClosed(popupId)
                                    background: Rectangle {
                                        color: Colors.surfaceOverlay
                                        border.color: Colors.surfaceBorder
                                        radius: Theme.radiusMd
                                        border.width: 1
                                        clip: true
                                        Honeycomb {
                                            anchors.fill: parent
                                            cellSize: Theme.honeycombCell
                                            lineColor: Colors.honeycombLineFaint
                                            opacity: 0.5
                                        }
                                        Rectangle {
                                            anchors.left: parent.left
                                            anchors.right: parent.right
                                            anchors.top: parent.top
                                            height: 1
                                            color: Colors.insetHighlightSoft
                                            z: Theme.zLocal1
                                        }
                                        CornerTicks {
                                            anchors.fill: parent
                                            inset: 5
                                            tickSize: 7
                                            thickness: 1
                                            color: Colors.accent30
                                            z: Theme.zLocal1
                                        }
                                    }
                                    Flickable {
                                        anchors.fill: parent
                                        clip: true
                                        contentHeight: langCol.implicitHeight
                                        boundsBehavior: Flickable.StopAtBounds
                                        ScrollBar.vertical: StyledScrollBar { thin: true }
                                        ColumnLayout {
                                            id: langCol
                                            width: parent.width
                                            spacing: 2
                                        Repeater {
                                            id: langRepeater
                                            model: I18n.availableLanguages
                                            delegate: Rectangle {
                                                required property var modelData
                                                required property int index
                                                readonly property bool sel: I18n.language === modelData
                                                activeFocusOnTab: true
                                                Accessible.role: Accessible.Button
                                                Accessible.name: I18n.languageDisplayName(modelData)
                                                Keys.onReturnPressed: lngMa.clicked(null)
                                                Keys.onSpacePressed: lngMa.clicked(null)
                                                Keys.onUpPressed: { var p = langRepeater.itemAt(index - 1); if (p) p.forceActiveFocus() }
                                                Keys.onDownPressed: { var n = langRepeater.itemAt(index + 1); if (n) n.forceActiveFocus() }
                                                Layout.fillWidth: true
                                                height: 34
                                                radius: Theme.radiusSm
                                                color: lngMa.containsMouse ? Colors.surfaceHover : (sel ? Colors.accent10 : Colors.transparent)
                                                border.width: sel ? 1 : 0
                                                border.color: Colors.accent30
                                                RowLayout {
                                                    anchors.fill: parent
                                                    anchors.leftMargin: Theme.gapCard
                                                    anchors.rightMargin: Theme.spacingSm
                                                    spacing: Theme.spacingSm
                                                    Text {
                                                        text: I18n.languageDisplayName(modelData)
                                                        color: sel ? Colors.textPrimary : Colors.textSecondary
                                                        font.pixelSize: Theme.fontLabel.pixelSize
                                                        font.weight: sel ? Font.Bold : Font.Normal
                                                        Layout.fillWidth: true
                                                    }
                                                    Icon {
                                                        visible: sel
                                                        name: "check"
                                                        size: 13
                                                        emphasis: true
                                                        color: Colors.accentHover
                                                    }
                                                }
                                                MouseArea { id: lngMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: { I18n.setLanguage(modelData); langPopup.close() } }
                                            }
                                        }
                                        }
                                    }
                                }
                            }
                            Text {
                                text: qsTr("Interface language. Some catalog text may stay in English.")
                                color: Colors.textMuted
                                font.pixelSize: Theme.fontLabel.pixelSize
                                wrapMode: Text.WordWrap
                                Layout.fillWidth: true
                                Layout.topMargin: Theme.spacingSm
                                Layout.bottomMargin: Theme.padSection
                            }

                            // LIBRARY
                                                        SectionHeader {
                                text: qsTr("LIBRARY");
                                Layout.fillWidth: true;
                                Layout.bottomMargin: Theme.gapCard
                            }
                            ToggleRow {
                                title: qsTr("Show built-in characters")
                                desc: qsTr("Toggle the starter characters in your Library.")
                                checked: Config.showBuiltinCharacters
                                onToggled: (v) => Config.showBuiltinCharacters = v
                            }
                        }

                        // ════════════════════════ CAMERA ═══════════════════════
                        ColumnLayout {
                            visible: root.activeTab === "camera"
                            Layout.fillWidth: true
                            spacing: 0

                                                        SectionHeader {
                                text: qsTr("CAMERA DEVICE");
                                Layout.fillWidth: true;
                                Layout.bottomMargin: Theme.gapCard
                            }
                            Rectangle {
                                id: devBox
                                Layout.fillWidth: true
                                height: 46
                                radius: Theme.radiusMd
                                activeFocusOnTab: true
                                Accessible.role: Accessible.Button
                                Accessible.name: qsTr("Camera device")
                                Keys.onReturnPressed: devPopup.visible ? devPopup.close() : devPopup.open()
                                Keys.onSpacePressed: devPopup.visible ? devPopup.close() : devPopup.open()
                                FocusRing { shown: parent.activeFocus; ringRadius: Theme.radiusMd }
                                color: devPopup.visible ? Colors.surfaceFocus
                                     : devSelMa.containsMouse ? Colors.surfaceRaised
                                     : Colors.surfaceBase
                                border.color: devPopup.visible ? Colors.accent40
                                             : devSelMa.containsMouse ? Colors.surfaceBorderStrong
                                             : Colors.surfaceBorder
                                border.width: 1
                                RowLayout {
                                    anchors.fill: parent
                                    anchors.leftMargin: Theme.gapCard
                                    anchors.rightMargin: Theme.spacingMd
                                    spacing: Theme.gapCard
                                    Rectangle {
                                        width: 26; height: 26
                                        radius: Theme.radiusSm
                                        color: Colors.overlay40
                                        border.color: Colors.surfaceBorderSubtle
                                        border.width: 1
                                        Icon { anchors.centerIn: parent; name: "video"; size: 13; color: Colors.textMuted }
                                    }
                                    Text {
                                        // Empty state: no devices enumerated — say so instead of
                                        // implying a working default camera.
                                        text: CameraCtrl.availableDevices.length > 0
                                              ? (CameraCtrl.currentDeviceName || qsTr("Default camera"))
                                              : (CameraCtrl.lastError.length > 0 ? CameraCtrl.lastError : qsTr("No camera detected"))
                                        color: CameraCtrl.availableDevices.length > 0 ? Colors.textPrimary : Colors.statusWarning
                                        font.pixelSize: Theme.fontMono.pixelSize
                                        font.weight: Font.Bold
                                        Layout.fillWidth: true
                                        elide: Text.ElideMiddle
                                    }
                                    Icon {
                                        name: "chevron-down"
                                        size: 14
                                        color: devPopup.visible ? Colors.accentHover : Colors.textMuted
                                        rotation: devPopup.visible ? 180 : 0
                                    }
                                }
                                MouseArea {
                                    id: devSelMa
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: devPopup.visible ? devPopup.close() : devPopup.open()
                                }

                                Popup {
                                    id: devPopup
                                    property string popupId: "settings-camera-popup"
                                    y: -height - 6 // open upward so a long device list never overflows the drawer bottom
                                    x: 0
                                    width: Math.min(340, root.width - 40)
                                    height: Math.min(240, Math.max(1, CameraCtrl.availableDevices.length) * 34
                                                     + Math.max(0, CameraCtrl.availableDevices.length - 1) * 2 + 16)
                                    padding: Theme.spacingSm
                                    closePolicy: Popup.CloseOnEscape
                                    onOpened: {
                                        App.modalOpened(popupId)
                                        Qt.callLater(function () {
                                            var it = devRepeater.itemAt(0)
                                            if (it) it.forceActiveFocus()
                                        })
                                    }
                                    onClosed: App.modalClosed(popupId)
                                    Component.onDestruction: App.modalClosed(popupId)
                                    background: Rectangle {
                                        color: Colors.surfaceOverlay
                                        border.color: Colors.surfaceBorder
                                        radius: Theme.radiusMd
                                        border.width: 1
                                        clip: true
                                        Honeycomb {
                                            anchors.fill: parent
                                            cellSize: Theme.honeycombCell
                                            lineColor: Colors.honeycombLineFaint
                                            opacity: 0.5
                                        }
                                        Rectangle {
                                            anchors.left: parent.left
                                            anchors.right: parent.right
                                            anchors.top: parent.top
                                            height: 1
                                            color: Colors.insetHighlightSoft
                                            z: Theme.zLocal1
                                        }
                                        CornerTicks {
                                            anchors.fill: parent
                                            inset: 5
                                            tickSize: 7
                                            thickness: 1
                                            color: Colors.accent30
                                            z: Theme.zLocal1
                                        }
                                    }
                                    Flickable {
                                        anchors.fill: parent
                                        clip: true
                                        // Computed height: ColumnLayout+Repeater implicitHeight is 0.
                                        contentHeight: Math.max(34, CameraCtrl.availableDevices.length * 34
                                                                + Math.max(0, CameraCtrl.availableDevices.length - 1) * 2)
                                        boundsBehavior: Flickable.StopAtBounds
                                        ScrollBar.vertical: StyledScrollBar { thin: true }
                                    ColumnLayout {
                                        id: devCol
                                        width: parent.width
                                        spacing: 2
                                        // Camera empty state — a real row instead of a blank popup.
                                        Rectangle {
                                            visible: CameraCtrl.availableDevices.length === 0
                                            Layout.fillWidth: true
                                            height: 34
                                            radius: Theme.radiusSm
                                            color: Colors.statusWarning05
                                            border.width: 1
                                            border.color: Colors.statusWarning20
                                            RowLayout {
                                                anchors.fill: parent
                                                anchors.leftMargin: Theme.gapCard
                                                anchors.rightMargin: Theme.spacingSm
                                                spacing: Theme.spacingSm
                                                Icon { name: "alert-circle"; size: 13; color: Colors.statusWarning }
                                                Text {
                                                    text: CameraCtrl.lastError.length > 0 ? CameraCtrl.lastError : qsTr("No cameras detected — check connection and permissions")
                                                    color: Colors.statusWarning
                                                    font.pixelSize: Theme.fontLabel.pixelSize
                                                    elide: Text.ElideRight
                                                    Layout.fillWidth: true
                                                }
                                            }
                                        }
                                        Repeater {
                                            id: devRepeater
                                            model: CameraCtrl.availableDevices
                                            delegate: Rectangle {
                                                required property string modelData
                                                required property int index
                                                readonly property bool sel: CameraCtrl.currentDeviceName === modelData
                                                activeFocusOnTab: true
                                                Accessible.role: Accessible.Button
                                                Accessible.name: modelData
                                                Keys.onReturnPressed: dvMa.clicked(null)
                                                Keys.onSpacePressed: dvMa.clicked(null)
                                                Keys.onUpPressed: { var p = devRepeater.itemAt(index - 1); if (p) p.forceActiveFocus() }
                                                Keys.onDownPressed: { var n = devRepeater.itemAt(index + 1); if (n) n.forceActiveFocus() }
                                                Layout.fillWidth: true
                                                height: 34
                                                radius: Theme.radiusSm
                                                color: dvMa.containsMouse ? Colors.surfaceHover : (sel ? Colors.accent10 : Colors.transparent)
                                                border.width: sel ? 1 : 0
                                                border.color: Colors.accent30
                                                RowLayout {
                                                    anchors.fill: parent
                                                    anchors.leftMargin: Theme.gapCard
                                                    anchors.rightMargin: Theme.spacingSm
                                                    spacing: Theme.spacingSm
                                                    Rectangle { width: 6; height: 6; radius: Theme.radiusXl; color: sel ? Colors.accent : Colors.textMuted }
                                                    Text {
                                                        text: modelData
                                                        color: sel ? Colors.textPrimary : Colors.textSecondary
                                                        font.pixelSize: Theme.fontLabel.pixelSize
                                                        font.weight: sel ? Font.Bold : Font.Normal
                                                        elide: Text.ElideMiddle
                                                        Layout.fillWidth: true
                                                    }
                                                    Icon {
                                                        visible: sel
                                                        name: "check"
                                                        size: 13
                                                        emphasis: true
                                                        color: Colors.accentHover
                                                    }
                                                }
                                                MouseArea { id: dvMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: { CameraCtrl.selectDevice(CameraCtrl.deviceIdAt(index)); devPopup.close() } }
                                            }
                                        }
                                    }
                                    }
                                }
                            }

                                                        SectionHeader {
                                text: qsTr("RESOLUTION");
                                Layout.fillWidth: true;
                                Layout.bottomMargin: Theme.gapCard
                            }
                            Text {
                                text: qsTr("HD (locked)")
                                color: Colors.textSecondary
                                font.pixelSize: Theme.fontMono.pixelSize
                                Layout.fillWidth: true
                            }
                            Text {
                                text: qsTr("Resolution follows your plan's engine tier.")
                                color: Colors.textMuted
                                font.pixelSize: Theme.fontLabel.pixelSize
                                Layout.topMargin: Theme.spacingSm
                                Layout.fillWidth: true
                                wrapMode: Text.WordWrap
                            }
                        }

                        // ════════════════════════ STREAM ═══════════════════════
                        ColumnLayout {
                            visible: root.activeTab === "stream"
                            Layout.fillWidth: true
                            spacing: 0

                            RowLayout {
                                Layout.fillWidth: true
                                Layout.bottomMargin: Theme.spacingMd
                                                                SectionHeader {
                                    text: qsTr("OBS STREAM OUTPUT");
                                    Layout.fillWidth: true;
                                }
                                // Shared StatusPill (explicit pill geometry,
                                // semantic dot) instead of a hand-rolled box.
                                StatusPill {
                                    status: StreamServer.running ? "connected" : "idle"
                                    text: StreamServer.running ? qsTr("Active") : qsTr("Inactive")
                                    Layout.alignment: Qt.AlignVCenter
                                }
                            }

                            // URL box (Electron: p-4 cursor-grab card, label inside,
                            // accent 13px mono URL, drag dots, in-box compact copy)
                            Rectangle {
                                Layout.fillWidth: true
                                Layout.preferredHeight: urlCol.implicitHeight + 40
                                radius: Theme.radiusLg
                                color: Colors.surfaceBase
                                border.color: urlHover.containsMouse ? Colors.accent30 : Colors.surfaceBorder
                                border.width: 1

                                ColumnLayout {
                                    id: urlCol
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.top: parent.top
                                    anchors.margins: Theme.padSection
                                    spacing: Theme.gapCard

                                    RowLayout {
                                        Layout.fillWidth: true
                                                                                SectionHeader {
                                            text: qsTr("BROWSER SOURCE URL");
                                            Layout.fillWidth: true;
                                        }
                                        Item { Layout.fillWidth: true }
                                        // Drag dots (grip)
                                        Row {
                                            spacing: 2
                                            Repeater {
                                                model: 2
                                                Column {
                                                    spacing: 3
                                                    Repeater {
                                                        model: 2
                                                        Rectangle {
                                                            width: 2; height: 2; radius: Theme.radiusHairline
                                                            color: urlHover.containsMouse ? Colors.accent60
                                                                 : Colors.textMuted40
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }

                                    Text {
                                        Layout.fillWidth: true
                                        text: StreamServer.urlDisplay || VirtualCamera.obsBrowserSourceUrl
                                        color: Colors.accent
                                        font.family: Theme.fontMono.family
                                        font.pixelSize: Theme.fontUi.pixelSize
                                        wrapMode: Text.WrapAnywhere
                                    }

                                    // Divider + compact in-box copy (Electron)
                                    Rectangle { Layout.fillWidth: true; height: 1; color: Colors.surfaceBorderSubtle }
                                    RowLayout {
                                        Layout.fillWidth: true
                                        Item { Layout.fillWidth: true }
                                        SecondaryButton {
                                            compact: true
                                            text: root.copiedFlash.length > 0 && root.copiedFlash === qsTr("Copied") ? qsTr("Copied") : qsTr("Copy")
                                            onClicked: {
                                                StreamServer.running ? StreamServer.copyStreamUrl() : Backend.copyToClipboard(VirtualCamera.obsBrowserSourceUrl)
                                                root.copiedFlash = qsTr("Copied")
                                                copyFlashTimer.restart()
                                            }
                                        }
                                        Timer {
                                            id: copyFlashTimer
                                            interval: 2000
                                            onTriggered: root.copiedFlash = ""
                                        }
                                    }
                                }

                            // Below the content so the in-box Copy button stays clickable.
                            MouseArea {
                                id: urlHover
                                anchors.fill: parent
                                z: Theme.zUnder
                                hoverEnabled: true
                                cursorShape: Qt.PointingHandCursor
                                onClicked: {
                                    StreamServer.running ? StreamServer.copyStreamUrl() : Backend.copyToClipboard(VirtualCamera.obsBrowserSourceUrl)
                                    root.copiedFlash = qsTr("Copied")
                                    copyFlashTimer.restart()
                                }
                            }
                            }

                            RowLayout {
                                Layout.fillWidth: true
                                Layout.topMargin: 14
                                spacing: Theme.spacingSm
                                SecondaryButton {
                                    text: StreamServer.running ? qsTr("Stop output") : qsTr("Start output")
                                    onClicked: {
                                        StreamServer.port = Config.streamPort
                                        if (StreamServer.running)
                                            StreamServer.stop()
                                        else
                                            StreamServer.start()
                                    }
                                }
                                // Stream port with validation — the MJPEG server only
                                // binds 1024–65535; if the port is busy it falls back to
                                // the next free port and the URL box shows the bound one.
                                Text {
                                    text: qsTr("Port")
                                    color: Colors.textMuted
                                    font.pixelSize: Theme.fontLabel.pixelSize
                                    Layout.alignment: Qt.AlignVCenter
                                }
                                TextField {
                                    id: streamPortField
                                    Layout.preferredWidth: 90
                                    text: String(Config.streamPort)
                                    placeholderText: "4789"
                                    validator: IntValidator { bottom: 1024; top: 65535 }
                                    onEditingFinished: {
                                        if (root.isValidStreamPort(text)) {
                                            Config.streamPort = parseInt(text.trim(), 10)
                                        } else {
                                            App.notify(qsTr("Port must be between 1024 and 65535"), "warning")
                                            text = Qt.binding(function () { return String(Config.streamPort) })
                                        }
                                    }
                                }
                            }

                            Text {
                                text: qsTr("How to add LiveMorph to OBS")
                                color: Colors.textPrimary
                                font.pixelSize: Theme.fontMono.pixelSize
                                font.weight: Font.Bold
                                Layout.topMargin: 22
                                Layout.bottomMargin: Theme.gapCard
                            }
                            // 3 steps (Electron): Browser Source / Window
                            // Capture / Direct MJPEG w/ badges + code block
                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: Theme.spacingMd

                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 2
                                    RowLayout {
                                        spacing: Theme.spacingSm
                                        Text {
                                            text: qsTr("Browser Source:")
                                            color: Colors.textPrimary
                                            font.pixelSize: Theme.fontMono.pixelSize
                                            font.weight: Font.Normal
                                        }
                                        Rectangle {
                                            width: recBadge.implicitWidth + 10
                                            height: 15
                                            radius: Theme.radiusSm
                                            color: Colors.transparent
                                            border.color: Colors.accent70
                                            border.width: 1
                                            Text {
                                                id: recBadge
                                                anchors.centerIn: parent
                                                text: qsTr("RECOMMENDED")
                                                color: Colors.accent70
                                                font.pixelSize: Theme.fontMicro.pixelSize
                                                font.family: Theme.fontMono.family
                                                font.letterSpacing: 1.0
                                            }
                                        }
                                    }
                                    Text {
                                        text: qsTr("Add a Browser Source with the URL above. LiveMorph streams MJPEG at full frame size — no capture card needed.")
                                        color: Colors.textMuted
                                        font.pixelSize: Theme.fontLabel.pixelSize
                                        wrapMode: Text.WordWrap
                                        Layout.fillWidth: true
                                    }
                                }

                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 2
                                    Text {
                                        text: qsTr("Window Capture:")
                                        color: Colors.textPrimary
                                        font.pixelSize: Theme.fontMono.pixelSize
                                        font.weight: Font.Normal
                                    }
                                    Text {
                                        text: qsTr("Capture the Preview window (1280×720, OBS-capturable). Use Clean Mode (Ctrl+Shift+C) to hide its toolbar.")
                                        color: Colors.textMuted
                                        font.pixelSize: Theme.fontLabel.pixelSize
                                        wrapMode: Text.WordWrap
                                        Layout.fillWidth: true
                                    }
                                }

                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 2
                                    RowLayout {
                                        spacing: Theme.spacingSm
                                        Text {
                                            text: qsTr("Direct MJPEG:")
                                            color: Colors.textPrimary
                                            font.pixelSize: Theme.fontMono.pixelSize
                                            font.weight: Font.Normal
                                        }
                                        Rectangle {
                                            width: advBadge.implicitWidth + 10
                                            height: 15
                                            radius: Theme.radiusSm
                                            color: Colors.transparent
                                            border.color: Colors.surfaceBorder
                                            border.width: 1
                                            Text {
                                                id: advBadge
                                                anchors.centerIn: parent
                                                text: qsTr("ADVANCED")
                                                color: Colors.textMuted
                                                font.pixelSize: Theme.fontMicro.pixelSize
                                                font.family: Theme.fontMono.family
                                                font.letterSpacing: 1.0
                                            }
                                        }
                                    }
                                    Rectangle {
                                        Layout.fillWidth: true
                                        Layout.preferredHeight: 30
                                        radius: Theme.radiusSm
                                        color: Colors.overlay40 // surface-overlay/50
                                        Text {
                                            anchors.left: parent.left
                                            anchors.leftMargin: Theme.spacingSm
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: StreamServer.urlDisplay || qsTr("http://127.0.0.1:%1/stream (starts with the app)").arg(Constants.defaultStreamPort)
                                            color: Colors.accent70 // accent/70
                                            font.family: Theme.fontMono.family
                                            font.pixelSize: Theme.fontLabel.pixelSize
                                        }
                                        MouseArea {
                                            anchors.fill: parent
                                            cursorShape: Qt.PointingHandCursor
                                            onClicked: {
                                                StreamServer.running ? StreamServer.copyStreamUrl() : Backend.copyToClipboard(VirtualCamera.obsBrowserSourceUrl)
                                                App.notify(qsTr("URL copied"), "success")
                                            }
                                        }
                                    }
                                }
                            }

                            // Output behavior (Electron: pt-4 border-t + heading)
                            Rectangle { Layout.fillWidth: true; height: 1; color: Colors.surfaceBorderSubtle; Layout.topMargin: Theme.spacingLg }
                                                        SectionHeader {
                                text: qsTr("OUTPUT BEHAVIOR");
                                Layout.fillWidth: true;
                                Layout.topMargin: 14
                                Layout.bottomMargin: Theme.spacingSm
                            }

                            ToggleRow {
                                title: qsTr("Swap output only")
                                desc: qsTr("If a swap drops out, your preview and OBS output hold the last swapped frame instead of revealing your camera. Falls back to black before your first frame.")
                                checked: !Config.showCameraBeforeSwap
                                onToggled: (v) => Config.showCameraBeforeSwap = !v
                                Layout.topMargin: 18
                            }
                        }

                        // ════════════════════════ RECORDING ═══════════════════════
                        ColumnLayout {
                            visible: root.activeTab === "recording"
                            Layout.fillWidth: true
                            spacing: 0

                                                        SectionHeader {
                                text: qsTr("SESSION RECORDING");
                                Layout.fillWidth: true;
                                Layout.bottomMargin: Theme.spacingSm
                            }
                            Text {
                                text: qsTr("Save your swap session to a local video file. Recording does not cost extra credits.")
                                color: Colors.textSecondary
                                font.pixelSize: Theme.fontLabel.pixelSize
                                wrapMode: Text.WordWrap
                                Layout.fillWidth: true
                                Layout.bottomMargin: 18
                            }

                            Text {
                                text: qsTr("Save recordings to")
                                color: Colors.textPrimary
                                font.pixelSize: Theme.fontMono.pixelSize
                                font.weight: Font.Bold
                            }
                            RowLayout {
                                Layout.fillWidth: true
                                Layout.topMargin: Theme.spacingSm
                                spacing: Theme.spacingSm
                                Rectangle {
                                    Layout.fillWidth: true
                                    height: 40 // matches the 40px Change… button beside it
                                    radius: Theme.inputRadius
                                    color: Colors.surfaceBase
                                    border.color: Colors.surfaceBorder
                                    border.width: 1
                                    Text {
                                        anchors.left: parent.left
                                        anchors.leftMargin: Theme.spacingMd
                                        anchors.verticalCenter: parent.verticalCenter
                                        width: parent.width - 24
                                        text: Recording.outputDirectory || qsTr("Default videos folder")
                                        color: Colors.textSecondary
                                        font.family: Theme.fontMono.family
                                        font.pixelSize: Theme.fontLabel.pixelSize
                                        elide: Text.ElideMiddle
                                    }
                                }
                                SecondaryButton {
                                    text: qsTr("Change…")
                                    onClicked: folderDialog.open()
                                }
                            }
                            Text {
                                text: qsTr("Videos land here with timestamped filenames.")
                                color: Colors.textMuted
                                font.pixelSize: Theme.fontLabel.pixelSize
                                Layout.topMargin: Theme.spacingSm
                                Layout.bottomMargin: Theme.padSection
                                Layout.fillWidth: true
                                wrapMode: Text.WordWrap
                            }

                            ToggleRow {
                                title: qsTr("Auto-record swaps")
                                desc: qsTr("Recording starts by itself when your swap goes live and saves when the swap ends. You can still stop it anytime with the record button.")
                                checked: Config.autoRecord
                                onToggled: (v) => Config.autoRecord = v
                                Layout.bottomMargin: Theme.padSection
                            }

                            Text {
                                text: qsTr("Quality")
                                color: Colors.textPrimary
                                font.pixelSize: Theme.fontMono.pixelSize
                                font.weight: Font.Bold
                                Layout.bottomMargin: Theme.gapCard
                            }
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: Theme.gapCard
                                Repeater {
                                    model: [
                                        { label: qsTr("Standard"), sub: qsTr("~20 MB/min"), value: "balanced" },
                                        { label: qsTr("High"),     sub: qsTr("~30 MB/min"), value: "high" }
                                    ]
                                    delegate: Rectangle {
                                        required property var modelData
                                        id: qualCard
                                        readonly property bool selected: Config.recordingQuality === modelData.value
                                        readonly property bool hovered: qualMa.containsMouse
                                        Layout.fillWidth: true
                                        height: 60
                                        radius: Theme.radiusMd
                                        color: selected ? Colors.accent06
                                             : hovered ? Colors.overlay30
                                             : Colors.surfaceBase
                                        border.color: selected ? Colors.accent40
                                                    : hovered ? Colors.surfaceBorderStrong
                                                    : Colors.surfaceBorder
                                        border.width: 1

                                        ColumnLayout {
                                            anchors.fill: parent
                                            anchors.leftMargin: Theme.spacingMd
                                            anchors.rightMargin: Theme.spacingMd
                                            anchors.topMargin: Theme.gapCard
                                            anchors.bottomMargin: Theme.gapCard
                                            spacing: 2

                                            RowLayout {
                                                Layout.fillWidth: true
                                                Text {
                                                    text: modelData.label
                                                    color: Colors.textPrimary
                                                    font.pixelSize: Theme.fontMono.pixelSize
                                                    font.weight: Font.Normal
                                                }
                                                Item { Layout.fillWidth: true }
                                                Icon {
                                                    visible: qualCard.selected
                                                    name: "check"
                                                    size: 12
                                                    emphasis: true
                                                    color: Colors.accent
                                                }
                                            }
                                            Text {
                                                text: modelData.sub
                                                color: Colors.textMuted
                                                font.pixelSize: Theme.fontMonoTiny.pixelSize
                                                font.family: Theme.fontMono.family
                                            }
                                        }

                                        MouseArea { id: qualMa; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: Config.recordingQuality = modelData.value }
                                    }
                                }
                            }

                            // Orphan recovery (kept Qt improvement — crash safety)
                                                        SectionHeader {
                                text: qsTr("CRASH RECOVERY");
                                Layout.fillWidth: true;
                                Layout.topMargin: Theme.spacingXl
                                Layout.bottomMargin: Theme.spacingSm
                            }
                            // Scan button on its own row; the recent-recordings
                            // list gets the full width BELOW it (previously both
                            // sat in one RowLayout, crushing the button).
                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: Theme.spacingSm
                                SecondaryButton {
                                    text: qsTr("Scan orphan recordings")
                                    onClicked: {
                                        Recording.scanOrphans()
                                        App.notify(Recording.orphanRecordings.length > 0
                                                   ? qsTr("%1 unfinished recording(s) found").arg(Recording.orphanRecordings.length)
                                                   : qsTr("No unfinished recordings"), "info")
                                    }
                                }
                                // Recent recordings (Electron: row list w/ reveal)
                                ColumnLayout {
                                    visible: Recording.recentRecordings.length > 0
                                    Layout.fillWidth: true
                                    spacing: Theme.spacingXs
                                    Repeater {
                                        model: Recording.recentRecordings
                                        delegate: Rectangle {
                                            required property var modelData
                                            activeFocusOnTab: true
                                            Accessible.role: Accessible.Button
                                            Accessible.name: modelData.fileName || modelData.path || qsTr("Recording")
                                            Keys.onReturnPressed: recRowMa.clicked(null)
                                            Keys.onSpacePressed: recRowMa.clicked(null)
                                            FocusRing { shown: parent.activeFocus; ringRadius: Theme.radiusSm }
                                            Layout.fillWidth: true
                                            Layout.preferredHeight: 40
                                            radius: Theme.radiusSm
                                            color: recRowMa.containsMouse ? Colors.overlay20 : Colors.transparent
                                            border.color: Colors.surfaceBorderSubtle
                                            border.width: 1
                                            RowLayout {
                                                anchors.fill: parent
                                                anchors.leftMargin: Theme.spacingMd
                                                anchors.rightMargin: Theme.spacingMd
                                                spacing: Theme.spacingSm
                                                Icon { name: "video"; size: 14; color: Colors.textMuted50 }
                                                Text {
                                                    text: modelData.fileName || modelData.path || ""
                                                    color: Colors.textSecondary
                                                    font.family: Theme.fontMono.family
                                                    font.pixelSize: Theme.fontLabel.pixelSize
                                                    elide: Text.ElideMiddle
                                                    Layout.fillWidth: true
                                                }
                                                Text {
                                                    visible: (modelData.sizeText || "").length > 0
                                                    text: [modelData.sizeText, modelData.dateText].filter(Boolean).join(" · ")
                                                    color: Colors.textMuted
                                                    font.family: Theme.fontMono.family
                                                    font.pixelSize: Theme.fontMonoTiny.pixelSize
                                                }
                                                Text {
                                                    text: qsTr("SHOW IN FOLDER")
                                                    visible: recRowMa.containsMouse
                                                    color: Colors.accent
                                                    font.pixelSize: Theme.fontMonoTiny.pixelSize
                                                    font.family: Theme.fontMono.family
                                                    font.letterSpacing: 1.0
                                                }
                                            }
                                            MouseArea {
                                                id: recRowMa
                                                anchors.fill: parent
                                                hoverEnabled: true
                                                cursorShape: Qt.PointingHandCursor
                                                onClicked: Recording.revealPath(modelData.path || "")
                                            }
                                        }
                                    }
                                }
                            }
                            Repeater {
                                model: Recording.orphanRecordings
                                delegate: Rectangle {
                                    required property var modelData
                                    Layout.fillWidth: true
                                    Layout.topMargin: Theme.spacingSm
                                    Layout.preferredHeight: 40
                                    radius: Theme.radiusSm
                                    color: orphMa.containsMouse ? Colors.overlay20 : Colors.statusWarning05
                                    border.color: Colors.statusWarning20
                                    border.width: 1
                                    RowLayout {
                                        anchors.fill: parent
                                        anchors.leftMargin: Theme.spacingMd
                                        anchors.rightMargin: Theme.spacingMd
                                        spacing: Theme.spacingSm
                                        Icon { name: "alert-circle"; size: 13; color: Colors.statusWarning }
                                        Text {
                                            text: modelData.name || modelData.path
                                            color: Colors.statusWarning
                                            font.pixelSize: Theme.fontMonoTiny.pixelSize
                                            font.family: Theme.fontMono.family
                                            elide: Text.ElideMiddle
                                            Layout.fillWidth: true
                                        }
                                        GhostButton {
                                            text: qsTr("Recover")
                                            onClicked: Recording.recoverOrphan(modelData.path || modelData)
                                        }
                                        GhostButton {
                                            text: qsTr("Dismiss")
                                            onClicked: Recording.dismissOrphan(modelData.path || modelData)
                                        }
                                    }
                                    MouseArea {
                                        id: orphMa
                                        anchors.fill: parent
                                        z: Theme.zUnder // hover wash only — the action buttons stay clickable
                                        hoverEnabled: true
                                        acceptedButtons: Qt.NoButton
                                    }
                                }
                            }
                        }

                        // ════════════════════════ ACCOUNT ═══════════════════════
                        ColumnLayout {
                            visible: root.activeTab === "account"
                            Layout.fillWidth: true
                            spacing: 0

                                                        SectionHeader {
                                text: qsTr("ACCOUNT");
                                Layout.fillWidth: true;
                                Layout.bottomMargin: Theme.spacingMd
                            }
                            RowLayout {
                                Layout.fillWidth: true
                                spacing: Theme.spacingMd
                                Item {
                                    width: 38; height: 38
                                    Hexagon {
                                        anchors.centerIn: parent
                                        size: 40
                                        lineWidth: 1.5
                                        lineColor: Colors.accent40
                                        fillColor: Colors.accent
                                    }
                                    Text {
                                        anchors.centerIn: parent
                                        text: { const t = Auth.displayName.trim(); return t.length ? t[0].toUpperCase() : "?" }
                                        color: Colors.textOnAccent
                                        font.pixelSize: Theme.fontUi.pixelSize
                                        font.bold: true
                                    }
                                }
                                ColumnLayout {
                                    spacing: 3
                                    RowLayout {
                                        spacing: Theme.spacingSm
                                        Text {
                                            text: Auth.displayName || qsTr("—")
                                            color: Colors.textPrimary
                                            font.pixelSize: Theme.fontSmall.pixelSize
                                            font.weight: Font.Bold
                                            elide: Text.ElideMiddle
                                            Layout.fillWidth: true
                                        }
                                        Rectangle {
                                            width: tierTag.implicitWidth + 14
                                            height: 20
                                            radius: Theme.radiusFull
                                            border.width: 1
                                            readonly property bool isPro: Auth.tier === "pro"
                                            readonly property bool isMid: Auth.tier === "mid"
                                            readonly property bool isStarter: Auth.tier === "starter"
                                            color: isPro ? Colors.tierProBg
                                                : isMid ? Colors.tierMidBg
                                                : isStarter ? Colors.tierStarterBg
                                                : Colors.tierBasicBg
                                            border.color: isPro ? Colors.tierProBorder
                                                : isMid ? Colors.tierMidBorder
                                                : isStarter ? Colors.tierStarterBorder
                                                : Colors.tierBasicBorder
                                            Text {
                                                id: tierTag
                                                anchors.centerIn: parent
                                                text: Auth.tier.toUpperCase()
                                                color: parent.isPro ? Colors.tierProText
                                                     : parent.isMid ? Colors.tierMidText
                                                     : parent.isStarter ? Colors.tierStarterText
                                                     : Colors.tierBasicText
                                                font.family: Theme.fontMono.family
                                                font.pixelSize: Theme.fontMicro.pixelSize
                                                font.weight: Font.Bold
                                                font.letterSpacing: Theme.trackingEyebrow
                                            }
                                        }
                                    }
                                    Text {
                                        text: Auth.email || ""
                                        color: Colors.textMuted
                                        font.pixelSize: Theme.fontLabel.pixelSize
                                        elide: Text.ElideMiddle
                                        Layout.fillWidth: true
                                    }
                                }
                            }

                            SectionHeader {
                                text: qsTr("DECART CONNECTION")
                                Layout.fillWidth: true
                                Layout.topMargin: Theme.spacingXl
                                Layout.bottomMargin: Theme.gapCard
                            }
                            Text {
                                Layout.fillWidth: true
                                Layout.bottomMargin: Theme.spacingSm
                                text: qsTr("Normal mode (default): LiveMorph creates a backend session intent, connects through the backend proxy with a short-lived credential, and bills your LiveMorph credits.")
                                color: Colors.textMuted
                                font.pixelSize: Theme.fontLabel.pixelSize
                                wrapMode: Text.WordWrap
                            }
                            Text {
                                Layout.fillWidth: true
                                Layout.bottomMargin: Theme.spacingMd
                                text: qsTr("Direct mode (explicit opt-in): the Decart SDK connects directly to wss://api.decart.ai with your own key. Your Decart account is billed instead; no LiveMorph streaming intent, backend billing, or backend streaming limits apply. Your permanent key is never sent to the LiveMorph backend.")
                                color: Colors.textMuted
                                font.pixelSize: Theme.fontLabel.pixelSize
                                wrapMode: Text.WordWrap
                            }
                            Text {
                                Layout.fillWidth: true
                                Layout.bottomMargin: Theme.spacingSm
                                text: Config.customDecartKeyStatus
                                color: Config.hasCustomDecartKey ? Colors.accent : Colors.textMuted
                                font.pixelSize: Theme.fontMonoTiny.pixelSize
                                font.family: Theme.fontMono.family
                            }
                            TextField {
                                id: decartKeyField
                                Layout.fillWidth: true
                                Layout.bottomMargin: Theme.spacingSm
                                echoMode: TextInput.Password
                                inputMethodHints: Qt.ImhSensitiveData | Qt.ImhNoPredictiveText
                                placeholderText: qsTr("Paste a new Decart API key")
                                Accessible.name: qsTr("New Decart API key")
                                onAccepted: root.saveDecartKey()
                            }
                            RowLayout {
                                Layout.fillWidth: true
                                Layout.bottomMargin: Theme.spacingMd
                                spacing: Theme.spacingSm
                                PrimaryButton {
                                    text: qsTr("Save key securely")
                                    onClicked: root.saveDecartKey()
                                }
                                SecondaryButton {
                                    text: qsTr("Clear saved key")
                                    enabled: Config.hasCustomDecartKey
                                    onClicked: root.clearDecartKey()
                                }
                                Item { Layout.fillWidth: true }
                            }
                            ToggleRow {
                                Layout.fillWidth: true
                                Layout.bottomMargin: Theme.spacingSm
                                title: qsTr("Use my Decart account directly")
                                desc: qsTr("Off by default. Requires a securely saved, non-empty key. Changing this choice or the key stops any active session before reconnecting is allowed.")
                                checked: Config.directDecartMode
                                onToggled: (v) => {
                                    if (!Config.setDirectDecartMode(v)) {
                                        App.notify(qsTr("Save a non-empty Decart API key before enabling direct mode"), "warning")
                                    } else {
                                        App.notify(v ? qsTr("Direct Decart account mode enabled. LiveMorph backend streaming billing is bypassed.")
                                                     : qsTr("Normal backend-proxy mode enabled. LiveMorph credits and backend billing apply."), "info")
                                    }
                                }
                            }

                                                        SectionHeader {
                                text: qsTr("BILLING");
                                Layout.fillWidth: true;
                                Layout.topMargin: Theme.spacingXl
                                Layout.bottomMargin: Theme.gapCard
                            }
                            Rectangle {
                                Layout.fillWidth: true
                                Layout.preferredHeight: billCol.implicitHeight + 28 // p-3.5
                                radius: Theme.radiusMd
                                border.width: 1
                                border.color: (Auth.creditBalance + Auth.bonusBalance) < Constants.criticalCreditThreshold ? Colors.statusError20 // error/20
                                            : (Auth.creditBalance + Auth.bonusBalance) < Constants.lowCreditThreshold ? Colors.statusWarning20 // warning/20
                                            : Colors.surfaceBorder
                                color: (Auth.creditBalance + Auth.bonusBalance) < Constants.criticalCreditThreshold ? Colors.statusError05 // error/5
                                     : (Auth.creditBalance + Auth.bonusBalance) < Constants.lowCreditThreshold ? Colors.statusWarning05 // warning/5
                                     : Colors.overlay30 // surface-overlay/30

                                ColumnLayout {
                                    id: billCol
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.top: parent.top
                                    anchors.margins: 14
                                    spacing: Theme.spacingXs

                                                                        SectionHeader {
                                        text: qsTr("CREDIT BALANCE");
                                        Layout.fillWidth: true;
                                    }
                                    RowLayout {
                                        spacing: 6
                                        Text {
                                            text: (Auth.creditBalance + Auth.bonusBalance).toLocaleString(Qt.locale(I18n.uiLocaleName()), 'f', 0)
                                            color: (Auth.creditBalance + Auth.bonusBalance) < Constants.criticalCreditThreshold ? Colors.statusError
                                                 : (Auth.creditBalance + Auth.bonusBalance) < Constants.lowCreditThreshold ? Colors.statusWarning
                                                 : Colors.textPrimary
                                            font.pixelSize: Theme.fontBanner.pixelSize
                                            font.weight: Font.Bold
                                            font.family: Theme.fontMono.family
                                        }
                                        Text {
                                            text: qsTr("credits")
                                            color: Colors.textMuted
                                            font.pixelSize: Theme.fontLabel.pixelSize
                                            font.family: Theme.fontMono.family
                                            Layout.alignment: Qt.AlignBaseline
                                        }
                                    }
                                    Text {
                                        // Electron: "≈ {{time}} of swap time" — min or Xh Ym.
                                        // Bonus credits burn first server-side, so the estimate
                                        // counts credit + bonus (same as the buy-drawer balance bar).
                                        text: {
                                            const total = Math.max(0, Auth.creditBalance) + Math.max(0, Auth.bonusBalance)
                                            const mins = Math.max(0, Math.floor(total / Math.max(0.1, Session.creditsPerSecond * 60)))
                                            return qsTr("≈ %1 of swap time").arg(
                                                mins < 60 ? (mins + " min")
                                                : (Math.floor(mins / 60) + "h " + (mins % 60) + "m"))
                                        }
                                        color: Colors.textMuted
                                        font.pixelSize: Theme.fontMonoTiny.pixelSize
                                    }
                                    Text {
                                        visible: Auth.bonusBalance > 0
                                        text: qsTr("Includes %1 bonus credits").arg(Math.floor(Auth.bonusBalance))
                                        color: Colors.accent70
                                        font.pixelSize: Theme.fontMonoTiny.pixelSize
                                    }
                                    RowLayout {
                                        Layout.topMargin: Theme.spacingSm
                                        spacing: 14
                                        PrimaryButton {
                                            text: qsTr("Buy credits")
                                            heightOverride: 34
                                            onClicked: { root.open = false; App.openBuyCredits() }
                                        }
                                        Item { Layout.fillWidth: true }
                                    }
                                }
                            }
                            Text {
                                text: qsTr("View your usage & account on the web →")
                                color: billWebMa.containsMouse || activeFocus ? Colors.accentHover : Colors.accent
                                font.pixelSize: Theme.fontLabel.pixelSize
                                font.underline: billWebMa.containsMouse || activeFocus
                                activeFocusOnTab: true
                                Accessible.role: Accessible.Link
                                Accessible.name: text
                                Accessible.focusable: true
                                Keys.onReturnPressed: billWebMa.clicked(null)
                                Keys.onSpacePressed: billWebMa.clicked(null)
                                FocusRing { shown: parent.activeFocus; ringRadius: Theme.radiusSm }
                                Layout.topMargin: Theme.spacingMd
                                MouseArea {
                                    id: billWebMa
                                    anchors.fill: parent
                                    anchors.margins: -4
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: Backend.openExternal(Constants.urlBilling)
                                }
                            }
                            Text {
                                // Rates come from the server bootstrap (credits_per_second /
                                // hd_multiplier) — never a hardcoded "2".
                                text: (App.swapTier === "hd" && Backend.hdMultiplier > 1)
                                      ? qsTr("Standard: %1 credits = 1 second. HD: %2 credits = 1 second.")
                                            .arg(Backend.creditsPerSecond.toFixed(0))
                                            .arg((Backend.creditsPerSecond * Backend.hdMultiplier).toFixed(0))
                                      : qsTr("%1 credits = 1 second of live AI swap.").arg(Backend.creditsPerSecond.toFixed(0))
                                color: Colors.textMuted
                                font.pixelSize: Theme.fontMonoTiny.pixelSize
                                Layout.topMargin: Theme.gapCard
                                Layout.fillWidth: true
                                wrapMode: Text.WordWrap
                            }

                                                        SectionHeader {
                                text: qsTr("YOUR DATA");
                                Layout.fillWidth: true;
                                Layout.topMargin: Theme.spacingXl
                                Layout.bottomMargin: Theme.gapCard
                            }
                            Text {
                                text: qsTr("You have the right to access, export, or delete your data at any time. Requests are handled by our support team.")
                                color: Colors.textMuted
                                font.pixelSize: Theme.fontLabel.pixelSize
                                wrapMode: Text.WordWrap
                                Layout.fillWidth: true
                                Layout.bottomMargin: Theme.gapCard
                            }
                            RowLayout {
                                Layout.fillWidth: true
                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 2
                                    Text {
                                        text: qsTr("Export my data")
                                        color: Colors.textPrimary
                                        font.pixelSize: Theme.fontMono.pixelSize
                                        font.weight: Font.Normal
                                        Layout.fillWidth: true
                                    }
                                    Text {
                                        text: qsTr("We reply within 30 days.")
                                        color: Colors.textMuted
                                        font.pixelSize: Theme.fontMonoTiny.pixelSize
                                        wrapMode: Text.WordWrap
                                        Layout.fillWidth: true
                                    }
                                }
                                Text {
                                    text: qsTr("Request")
                                    color: exportLinkMa.containsMouse || activeFocus ? Colors.accentHover : Colors.accent
                                    font.pixelSize: Theme.fontLabel.pixelSize
                                    activeFocusOnTab: true
                                    Accessible.role: Accessible.Link
                                    Accessible.name: text
                                    Accessible.focusable: true
                                    Keys.onReturnPressed: exportLinkMa.clicked(null)
                                    Keys.onSpacePressed: exportLinkMa.clicked(null)
                                    FocusRing { shown: parent.activeFocus; ringRadius: Theme.radiusSm }
                                    MouseArea {
                                        id: exportLinkMa
                                        anchors.fill: parent
                                        anchors.margins: -4
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            Auth.exportData()
                                            App.notify(qsTr("Preparing data export…"), "info")
                                        }
                                    }
                                }
                            }
                            RowLayout {
                                Layout.fillWidth: true
                                Layout.topMargin: Theme.gapCard
                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 2
                                    Text {
                                        text: qsTr("Delete my account")
                                        color: Colors.textPrimary
                                        font.pixelSize: Theme.fontMono.pixelSize
                                        font.weight: Font.Normal
                                        Layout.fillWidth: true
                                    }
                                    Text {
                                        text: qsTr("Permanent. All data removed within 30 days.")
                                        color: Colors.textMuted
                                        font.pixelSize: Theme.fontMonoTiny.pixelSize
                                        wrapMode: Text.WordWrap
                                        Layout.fillWidth: true
                                    }
                                }
                                Text {
                                    text: qsTr("Request deletion")
                                    color: deleteLinkMa.containsMouse || activeFocus ? Colors.dangerHover : Colors.statusError
                                    font.pixelSize: Theme.fontLabel.pixelSize
                                    activeFocusOnTab: true
                                    Accessible.role: Accessible.Link
                                    Accessible.name: text
                                    Accessible.focusable: true
                                    Keys.onReturnPressed: deleteLinkMa.clicked(null)
                                    Keys.onSpacePressed: deleteLinkMa.clicked(null)
                                    FocusRing { shown: parent.activeFocus; ringRadius: Theme.radiusSm }
                                    MouseArea {
                                        id: deleteLinkMa
                                        anchors.fill: parent
                                        anchors.margins: -4
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: deleteAccountDialog.open()
                                    }
                                }
                            }
                            Text {
                                text: qsTr("Learn more about your rights")
                                color: learnRightsMa.containsMouse || activeFocus ? Colors.accentHover : Colors.accent
                                font.pixelSize: Theme.fontMonoTiny.pixelSize
                                activeFocusOnTab: true
                                Accessible.role: Accessible.Link
                                Accessible.name: text
                                Accessible.focusable: true
                                Keys.onReturnPressed: learnRightsMa.clicked(null)
                                Keys.onSpacePressed: learnRightsMa.clicked(null)
                                FocusRing { shown: parent.activeFocus; ringRadius: Theme.radiusSm }
                                Layout.topMargin: Theme.spacingSm
                                MouseArea {
                                    id: learnRightsMa
                                    anchors.fill: parent
                                    anchors.margins: -4
                                    hoverEnabled: true
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: Backend.openExternal(Constants.urlPrivacy)
                                }
                            }
                            RowLayout {
                                Layout.fillWidth: true
                                Layout.topMargin: 18
                                Item { Layout.fillWidth: true }
                                Text {
                                    text: qsTr("Sign out")
                                    color: signoutLinkMa.containsMouse || activeFocus ? Colors.textPrimary : Colors.textMuted
                                    font.pixelSize: Theme.fontLabel.pixelSize
                                    activeFocusOnTab: true
                                    Accessible.role: Accessible.Link
                                    Accessible.name: text
                                    Accessible.focusable: true
                                    Keys.onReturnPressed: signoutLinkMa.clicked(null)
                                    Keys.onSpacePressed: signoutLinkMa.clicked(null)
                                    FocusRing { shown: parent.activeFocus; ringRadius: Theme.radiusSm }
                                    MouseArea {
                                        id: signoutLinkMa
                                        anchors.fill: parent
                                        anchors.margins: -4
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: { root.open = false; Auth.signOut() }
                                    }
                                }
                            }
                            RowLayout {
                                Layout.fillWidth: true
                                Layout.topMargin: 6
                                Item { Layout.fillWidth: true }
                                Text {
                                    text: qsTr("Sign out on all devices")
                                    color: signoutAllMa.containsMouse || activeFocus ? Colors.textPrimary : Colors.textMuted
                                    font.pixelSize: Theme.fontLabel.pixelSize
                                    visible: Auth.isAuthenticated
                                    activeFocusOnTab: true
                                    Accessible.role: Accessible.Link
                                    Accessible.name: text
                                    Accessible.focusable: true
                                    Keys.onReturnPressed: signoutAllMa.clicked(null)
                                    Keys.onSpacePressed: signoutAllMa.clicked(null)
                                    FocusRing { shown: parent.activeFocus; ringRadius: Theme.radiusSm }
                                    MouseArea {
                                        id: signoutAllMa
                                        anchors.fill: parent
                                        anchors.margins: -4
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: Auth.logoutAllDevices()
                                    }
                                }
                            }
                        }

                        // ════════════════════════ ABOUT ═══════════════════════
                        ColumnLayout {
                            visible: root.activeTab === "about"
                            Layout.fillWidth: true
                            spacing: 0

                            // Centered hero (Electron About tab)
                            Item { Layout.fillWidth: true; Layout.preferredHeight: 8 }
                            Item {
                                Layout.alignment: Qt.AlignHCenter
                                width: 68; height: 68
                                Hexagon {
                                    anchors.centerIn: parent
                                    size: 68
                                    lineWidth: 2
                                    lineColor: Colors.accent
                                    fillColor: Colors.accent
                                }
                                Image {
                                    anchors.centerIn: parent
                                    source: "qrc:/assets/livemorph-icon.png"
                                    sourceSize.width: 128
                                    sourceSize.height: 128
                                    width: 40
                                    height: 40
                                    fillMode: Image.PreserveAspectFit
                                    smooth: true
                                }
                            }
                            Text {
                                Layout.alignment: Qt.AlignHCenter
                                Layout.topMargin: 14
                                text: qsTr("LiveMorph")
                                color: Colors.textPrimary
                                font.pixelSize: Theme.fontXl.pixelSize
                                font.weight: Font.Bold
                            }
                            Text {
                                Layout.alignment: Qt.AlignHCenter
                                Layout.topMargin: 2
                                text: qsTr("v%1").arg(App.appVersion)
                                color: Colors.textMuted
                                font.pixelSize: Theme.fontLabel.pixelSize
                            }

                            // Links row (Electron: horizontal, hairline dividers)
                            Flow {
                                Layout.fillWidth: true
                                Layout.topMargin: Theme.padSection
                                spacing: Theme.gapCard

                                Text {
                                    text: qsTr("What's new")
                                    color: aWhatsNewMa.containsMouse || activeFocus ? Colors.accent : Colors.textMuted
                                    font.pixelSize: Theme.fontLabel.pixelSize
                                    font.weight: Font.Normal
                                    activeFocusOnTab: true
                                    Accessible.role: Accessible.Link
                                    Accessible.name: text
                                    Accessible.focusable: true
                                    Keys.onReturnPressed: aWhatsNewMa.clicked(null)
                                    Keys.onSpacePressed: aWhatsNewMa.clicked(null)
                                    FocusRing { shown: parent.activeFocus; ringRadius: Theme.radiusSm }
                                    MouseArea { id: aWhatsNewMa; anchors.fill: parent; anchors.margins: -4; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: { root.open = false; App.showWhatsNew = true } }
                                }
                                Rectangle { width: 1; height: 12; color: Colors.surfaceBorderSubtle }
                                Text {
                                    text: qsTr("Replay tour")
                                    color: aTourMa.containsMouse || activeFocus ? Colors.accent : Colors.textMuted
                                    font.pixelSize: Theme.fontLabel.pixelSize
                                    font.weight: Font.Normal
                                    activeFocusOnTab: true
                                    Accessible.role: Accessible.Link
                                    Accessible.name: text
                                    Accessible.focusable: true
                                    Keys.onReturnPressed: aTourMa.clicked(null)
                                    Keys.onSpacePressed: aTourMa.clicked(null)
                                    FocusRing { shown: parent.activeFocus; ringRadius: Theme.radiusSm }
                                    MouseArea { id: aTourMa; anchors.fill: parent; anchors.margins: -4; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: { Config.onboardingDone = false; root.open = false; App.showTour = true } }
                                }
                                Rectangle { width: 1; height: 12; color: Colors.surfaceBorderSubtle }
                                Text {
                                    text: qsTr("Join our Discord")
                                    color: aDiscordMa.containsMouse || activeFocus ? Colors.accent : Colors.textMuted
                                    font.pixelSize: Theme.fontLabel.pixelSize
                                    font.weight: Font.Normal
                                    activeFocusOnTab: true
                                    Accessible.role: Accessible.Link
                                    Accessible.name: text
                                    Accessible.focusable: true
                                    Keys.onReturnPressed: aDiscordMa.clicked(null)
                                    Keys.onSpacePressed: aDiscordMa.clicked(null)
                                    FocusRing { shown: parent.activeFocus; ringRadius: Theme.radiusSm }
                                    MouseArea { id: aDiscordMa; anchors.fill: parent; anchors.margins: -4; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: Backend.openExternal(Constants.urlDiscord) }
                                }
                                Rectangle { width: 1; height: 12; color: Colors.surfaceBorderSubtle }
                                Text {
                                    text: qsTr("Visit site")
                                    color: aSiteMa.containsMouse || activeFocus ? Colors.accent : Colors.textMuted
                                    font.pixelSize: Theme.fontLabel.pixelSize
                                    font.weight: Font.Normal
                                    activeFocusOnTab: true
                                    Accessible.role: Accessible.Link
                                    Accessible.name: text
                                    Accessible.focusable: true
                                    Keys.onReturnPressed: aSiteMa.clicked(null)
                                    Keys.onSpacePressed: aSiteMa.clicked(null)
                                    FocusRing { shown: parent.activeFocus; ringRadius: Theme.radiusSm }
                                    MouseArea { id: aSiteMa; anchors.fill: parent; anchors.margins: -4; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: Backend.openExternal(Constants.urlSite) }
                                }
                            }

                            // Check for updates (Electron: bordered button + status)
                            RowLayout {
                                Layout.alignment: Qt.AlignHCenter
                                Layout.topMargin: 14
                                spacing: Theme.gapCard

                                // Shared accessible button (Electron: bordered
                                // button + status) instead of a custom rectangle.
                                SecondaryButton {
                                    visible: !(Backend.updateDownloading || Backend.updateDownloadedPath.length > 0)
                                    text: qsTr("Check for updates")
                                    onClicked: { Backend.checkUpdates(); App.notify(qsTr("Checking for updates…"), "info") }
                                }

                                // Update status line (Electron)
                                Text {
                                    visible: Backend.updateDownloading || Backend.updateDownloadedPath.length > 0
                                    text: Backend.updateDownloadedPath.length > 0 ? qsTr("UPDATE AVAILABLE")
                                         : qsTr("CHECKING…")
                                    color: Colors.accent
                                    font.pixelSize: Theme.fontMonoTiny.pixelSize
                                    font.family: Theme.fontMono.family
                                    font.letterSpacing: 1.5
                                    Rectangle {
                                        visible: parent.visible
                                        width: 6; height: 6; radius: Theme.radiusXl
                                        color: Colors.accent
                                        anchors.left: parent.right
                                        anchors.leftMargin: 6
                                        anchors.verticalCenter: parent.verticalCenter
                                    }
                                }

                                Rectangle {
                                    visible: Backend.updateDownloading
                                    width: 120; height: 4; radius: Theme.radiusSm
                                    color: Colors.surfaceOverlay
                                    Rectangle {
                                        width: parent.width * (Backend.updateProgress / 100.0)
                                        height: parent.height; radius: Theme.radiusSm
                                        color: Colors.accent
                                    }
                                }
                            }

                            // Footer (Electron: poweredBy + terms row, 10px)
                            Item { Layout.fillWidth: true; Layout.fillHeight: true; Layout.minimumHeight: 24 }
                            Rectangle { Layout.fillWidth: true; height: 1; color: Colors.borderSubtle40 } // subtle/40
                            Item { width: 1; height: 12 }
                            Text {
                                Layout.alignment: Qt.AlignHCenter
                                text: qsTr("Powered by Lucy 2")
                                color: lucyMa.containsMouse || activeFocus ? Colors.accent : Colors.textMuted
                                font.pixelSize: Theme.fontMonoTiny.pixelSize
                                activeFocusOnTab: true
                                Accessible.role: Accessible.Link
                                Accessible.name: text
                                Accessible.focusable: true
                                Keys.onReturnPressed: lucyMa.clicked(null)
                                Keys.onSpacePressed: lucyMa.clicked(null)
                                FocusRing { shown: parent.activeFocus; ringRadius: Theme.radiusSm }
                                MouseArea { id: lucyMa; anchors.fill: parent; anchors.margins: -4; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: Backend.openExternal(Constants.urlSite) }
                            }
                            RowLayout {
                                Layout.alignment: Qt.AlignHCenter
                                Layout.topMargin: 6
                                spacing: 6
                                Text {
                                    text: qsTr("Terms of Service")
                                    color: aTermsMa.containsMouse || activeFocus ? Colors.accent : Colors.textMuted
                                    font.pixelSize: Theme.fontMonoTiny.pixelSize
                                    activeFocusOnTab: true
                                    Accessible.role: Accessible.Link
                                    Accessible.name: text
                                    Accessible.focusable: true
                                    Keys.onReturnPressed: aTermsMa.clicked(null)
                                    Keys.onSpacePressed: aTermsMa.clicked(null)
                                    FocusRing { shown: parent.activeFocus; ringRadius: Theme.radiusSm }
                                    MouseArea { id: aTermsMa; anchors.fill: parent; anchors.margins: -3; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: Backend.openExternal(Constants.urlTerms) }
                                }
                                Text { text: "\u00b7"; color: Colors.textMuted20; font.pixelSize: Theme.fontMonoTiny.pixelSize }
                                Text {
                                    text: qsTr("Privacy Policy")
                                    color: aPrivMa.containsMouse || activeFocus ? Colors.accent : Colors.textMuted
                                    font.pixelSize: Theme.fontMonoTiny.pixelSize
                                    activeFocusOnTab: true
                                    Accessible.role: Accessible.Link
                                    Accessible.name: text
                                    Accessible.focusable: true
                                    Keys.onReturnPressed: aPrivMa.clicked(null)
                                    Keys.onSpacePressed: aPrivMa.clicked(null)
                                    FocusRing { shown: parent.activeFocus; ringRadius: Theme.radiusSm }
                                    MouseArea { id: aPrivMa; anchors.fill: parent; anchors.margins: -3; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: Backend.openExternal(Constants.urlPrivacy) }
                                }
                                Text { text: "\u00b7"; color: Colors.textMuted20; font.pixelSize: Theme.fontMonoTiny.pixelSize }
                                Text {
                                    text: qsTr("Acceptable Use")
                                    color: aAupMa.containsMouse || activeFocus ? Colors.accent : Colors.textMuted
                                    font.pixelSize: Theme.fontMonoTiny.pixelSize
                                    activeFocusOnTab: true
                                    Accessible.role: Accessible.Link
                                    Accessible.name: text
                                    Accessible.focusable: true
                                    Keys.onReturnPressed: aAupMa.clicked(null)
                                    Keys.onSpacePressed: aAupMa.clicked(null)
                                    FocusRing { shown: parent.activeFocus; ringRadius: Theme.radiusSm }
                                    // Same AUP URL as Help ▸ Read AUP and the upload-consent
                                    // dialog, so every entry point lands on one policy.
                                    MouseArea { id: aAupMa; anchors.fill: parent; anchors.margins: -3; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: Backend.openExternal(Constants.urlAup) }
                                }
                            }
                            Item { Layout.fillWidth: true; Layout.preferredHeight: 16 }

                            // DEVELOPER (kept Qt extras, collapsed)
                                                        SectionHeader {
                                text: qsTr("DEVELOPER");
                                Layout.fillWidth: true;
                                Layout.bottomMargin: Theme.gapCard
                            }
                            TextField {
                                id: apiUrlField
                                Layout.fillWidth: true
                                // Read-only while LIVEMORPH_API_URL is set — the env
                                // var wins over any saved value, so editing is futile.
                                enabled: !Backend.envApiUrlOverride
                                text: Config.apiBaseUrl
                                placeholderText: qsTr("Backend API base URL")
                                onEditingFinished: {
                                    if (!root.isValidApiBaseUrl(text)) {
                                        App.notify(qsTr("Invalid API URL — use an origin like https://api.example.com (no path)"), "warning")
                                        text = Qt.binding(function () { return Config.apiBaseUrl })
                                        return
                                    }
                                    Config.apiBaseUrl = text.trim()
                                }
                                Layout.bottomMargin: Theme.spacingSm
                            }
                            Text {
                                visible: Backend.envApiUrlOverride
                                Layout.fillWidth: true
                                Layout.bottomMargin: Theme.spacingSm
                                text: qsTr("Controlled by the LIVEMORPH_API_URL environment variable — Settings edits have no effect while it is set.")
                                color: Colors.accent70
                                font.pixelSize: Theme.fontMonoTiny.pixelSize
                                wrapMode: Text.WordWrap
                            }
                            TextField {
                                id: modelField
                                Layout.fillWidth: true
                                text: Config.defaultModel
                                placeholderText: qsTr("Model id (sent to proxy)")
                                onEditingFinished: {
                                    if (!root.isValidModelId(text)) {
                                        App.notify(qsTr("Invalid model id — 1–64 chars of letters, numbers, dot, dash or underscore"), "warning")
                                        text = Qt.binding(function () { return Config.defaultModel })
                                        return
                                    }
                                    Config.defaultModel = text.trim()
                                }
                                Layout.bottomMargin: Theme.spacingSm
                            }
                            ToggleRow {
                                title: qsTr("Start with camera")
                                desc: qsTr("Open the camera automatically after sign-in.")
                                checked: Config.startWithCamera
                                onToggled: (v) => Config.startWithCamera = v
                                Layout.bottomMargin: Theme.spacingSm
                            }
                            ToggleRow {
                                title: qsTr("Compact chrome")
                                desc: qsTr("Reduce bar heights on short windows.")
                                checked: Config.compactChrome
                                onToggled: (v) => Config.compactChrome = v
                                Layout.bottomMargin: Theme.spacingSm
                            }
                            ToggleRow {
                                title: qsTr("Identity lock by default")
                                desc: qsTr("Keep your real face, identity and background unchanged in new sessions.")
                                checked: Config.identityLockDefault
                                onToggled: (v) => Config.identityLockDefault = v
                                Layout.bottomMargin: Theme.spacingSm
                            }
                            SecondaryButton {
                                text: qsTr("Refresh account / balance")
                                onClicked: {
                                    Auth.refreshProfile()
                                    App.notify(qsTr("Refreshing profile…"), "info")
                                }
                            }
                        }
                    }
                    }

                }
            }
        }
    }


    FolderDialog {
        id: folderDialog
        title: qsTr("Choose recordings folder")
        onAccepted: {
            Recording.pickOutputDirectoryFromUrl(selectedFolder.toString())
            App.notify(qsTr("Output folder updated"), "success")
        }
    }

    ConfirmDialog {
        id: deleteAccountDialog
        modalId: "delete-account-confirm"
        title: qsTr("Delete account")
        message: qsTr("This permanently deletes your account and credits. This can't be undone.")
        confirmText: qsTr("Delete account")
        onAccepted: {
            Auth.deleteAccount()
            App.notify(qsTr("Account deletion requested"), "warning")
        }
    }
}
