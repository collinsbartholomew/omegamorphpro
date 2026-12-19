import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtMultimedia
import LiveMorph

/**
 * StageFrame — Electron s1 ground truth:
 *   rounded(4) constant border · corner brackets FLUSH at corners (1px,
 *   state-colored: white/15 · accent/45 warming · accent live · error/70) ·
 *   bottom ellipse glow (warming /10, live /30 with 6.5s pulse, error /20
 *   constant, no pulse) · STAGE pill (16,12) · top-right HUD: Swap-Active +
 *   credits pills · top-left REC pill · bottom-right OBS chip ·
 *   double-click hint · top hairline · idle "Ready to stream" ·
 *   connecting overlay (camera behind bg-black/50 + spinner + label) ·
 *   error overlay (bg-black/70 + panel-premium card).
 */
Rectangle {
    id: root
    color: Colors.surfaceBase
    radius: Theme.radiusLg
    clip: true
    // Live sessions get a bolder accent border; idle stays neutral.
    border.color: Session.isActive ? Colors.accent : Colors.surfaceBorder
    border.width: Session.isActive ? 2 : 1

    // Double-click the stage → popout (Electron hint parity)
    signal popoutRequested()
    property bool hovered: false
    MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.LeftButton
        propagateComposedEvents: true
        hoverEnabled: true
        z: Theme.zLocal1_5
        onDoubleClicked: root.popoutRequested()
        onClicked: function(mouse) { mouse.accepted = false }
        onPressed: function(mouse) { mouse.accepted = false }
        onEntered: root.hovered = true
        onExited: root.hovered = false
    }

    // ── Top hairline (solid white/6, no gradient) ──
    Rectangle {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        height: 1
        color: Colors.white06
        z: Theme.zLocal9
    }

    // ── Bottom ellipse glow ────────────────────────────────────────────
    // Electron net opacities: warming accent/20 @ 50% = 0.10; live
    // accent/30 pulsing 0.30↔0.216 (0.72×); error error/25 @ 80% = 0.20,
    // NO pulse.

    // GStreamer WebRTC morph surface
    MorphStage {
        id: morphStage
        anchors.fill: parent
        active: Session.isActive
        visible: Session.isActive
        z: Theme.zLocal1
    }

    // Local camera when not morphing
    VideoOutput {
        id: videoOut
        anchors.fill: parent
        fillMode: VideoOutput.PreserveAspectCrop
        visible: CameraCtrl.isActive && Config.showCameraBeforeSwap && (!Session.isActive || !Session.hasFrames)
        transform: Scale {
            origin.x: videoOut.width / 2
            xScale: CameraCtrl.mirrored ? -1 : 1
        }
        onVisibleChanged: if (visible) CameraCtrl.bindVideoOutput(videoOut)
        Component.onCompleted: if (visible) CameraCtrl.bindVideoOutput(videoOut)
    }

    // ── Inline camera-error pill (Electron: 11px, error/10 + error/25,
    //    alert icon 12, message + underlined "Try again") ────────────
    // Anchored BELOW the STAGE/REC pill row (top 12 + 22 high + 10 gap) so
    // the two never overlap, and stretched to the right edge: without
    // anchors.right the RowLayout keeps a zero width and the inner
    // Layout.fillWidth rectangle collapses to nothing. When a cooldown chip
    // is also up (Dashboard pins it at top 44, 28 high, centered) the pill
    // drops one chip-height lower so the two never overlap.
    RowLayout {
        visible: !CameraCtrl.isActive && !Session.isActive && CameraCtrl.lastError.length > 0
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.topMargin: Session.cooldownActive ? 80 : 44
        anchors.leftMargin: Theme.spacingLg
        anchors.rightMargin: Theme.spacingLg
        spacing: 6
        z: Theme.zLocal12
        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: 28
            radius: Theme.radiusMd
            color: Colors.statusError10
            border.color: Colors.statusError30
            border.width: 1
            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: Theme.gapCard
                anchors.rightMargin: Theme.gapCard
                spacing: 6
                Icon { name: "alert-circle"; size: 12; color: Colors.statusError }
                Text {
                    text: CameraCtrl.lastError
                    textFormat: Text.PlainText // server-derived — never rich text
                    color: Colors.statusError
                    font.pixelSize: Theme.fontLabel.pixelSize
                    elide: Text.ElideRight
                    Layout.fillWidth: true
                }
                Text {
                    text: qsTr("TRY AGAIN")
                    color: camRetryMa.containsMouse ? Colors.dangerHover : Colors.statusError
                    font.pixelSize: Theme.fontLabel.pixelSize
                    font.underline: true
                    MouseArea {
                        id: camRetryMa
                        anchors.fill: parent
                        anchors.margins: -4
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            // Retry = re-enumerate AND re-attempt start: a
                            // camera that failed to start stays inactive after
                            // a bare refresh, so start() must run too.
                            CameraCtrl.refreshDevices()
                            if (!CameraCtrl.isActive)
                                CameraCtrl.start()
                        }
                    }
                }
            }
        }
    }

    // ── STAGE label pill (top-left, 16/12 inset) ─────────────────────
    Rectangle {
        id: stagePill
        anchors.top: parent.top
        anchors.left: parent.left
        anchors.topMargin: Theme.spacingMd
        anchors.leftMargin: Theme.spacingLg
        height: 22
        width: stageLabel.implicitWidth + 16
        radius: Theme.radiusFull
        color: Colors.base70
        border.color: Colors.surfaceBorder
        border.width: 1
        z: Theme.zLocal5
        Text {
            id: stageLabel
            anchors.centerIn: parent
            text: qsTr("STAGE")
            color: Colors.textMuted
            font.family: Theme.fontMono.family
            font.pixelSize: Theme.fontMicro.pixelSize
            font.letterSpacing: 1.5
        }
    }

    // ── REC pill (Electron: flex sibling after STAGE, gap-2) ──────
    Rectangle {
        visible: Recording.isRecording
        anchors.verticalCenter: stagePill.verticalCenter
        anchors.left: stagePill.right
        anchors.leftMargin: Theme.spacingSm // gap-2
        anchors.topMargin: 0
        height: 22
        width: recRow.implicitWidth + 12
        radius: Theme.radiusFull
        color: Colors.scrimHeavy // bg-black/70
        border.color: Colors.statusError40
        border.width: 1
        z: Theme.zLocal7

        Row {
            id: recRow
            anchors.centerIn: parent
            spacing: 5
            Hexagon {
                size: 8
                lineWidth: 0
                fillColor: Colors.statusError
                anchors.verticalCenter: parent.verticalCenter
            }
            Text {
                text: {
                    var s = Recording.elapsedMs / 1000
                    var h = Math.floor(s / 3600)
                    var m = Math.floor((s % 3600) / 60)
                    var sec = Math.floor(s % 60)
                    var pad = function(v) { return v < 10 ? "0" + v : "" + v }
                    return h > 0 ? (h + ":" + pad(m) + ":" + pad(sec)) : (pad(m) + ":" + pad(sec))
                }
                color: Colors.white95 // white/95
                font.pixelSize: Theme.fontMicro.pixelSize
                font.family: Theme.fontMono.family
                anchors.verticalCenter: parent.verticalCenter
            }
        }
    }

    // Minimum-width HUD compaction: below the compact-chrome threshold the
    // stage is too narrow for both pills, so the Swap Active pill drops out
    // and only the credits pill (numbers only) remains in the top-right.
    readonly property bool hudCompact: width < Theme.compactChromeBelow

    // ── Top-right HUD (Electron: swap-active + credits in ONE row) ──
    Row {
        anchors.top: parent.top
        anchors.right: parent.right
        anchors.topMargin: Theme.spacingMd
        anchors.rightMargin: Theme.spacingLg
        spacing: Theme.spacingSm
        z: Theme.zLocal11

        // Swap Active pill: accent/10 + accent/20 border + pulsing dot
        Rectangle {
            visible: Session.isActive
            && Session.connectionStatus !== "connecting"
            && !Session.reconnecting
            && !root.hudCompact
            height: 24
            width: swapRow.implicitWidth + 16
            radius: Theme.radiusFull
            color: Colors.accent10
            border.color: Colors.accent20
            border.width: 1

            Row {
                id: swapRow
                anchors.centerIn: parent
                spacing: 6
                Hexagon {
                    size: 9
                    lineWidth: 0
                    fillColor: Colors.accent
                    anchors.verticalCenter: parent.verticalCenter
                }
                Text {
                    text: qsTr("SWAP ACTIVE")
                    color: Colors.accentHover
                    font.pixelSize: Theme.fontMonoTiny.pixelSize
                    font.capitalization: Font.AllUppercase
                    font.letterSpacing: 1.0
                    font.family: Theme.fontMono.family
                    horizontalAlignment: Text.AlignHCenter
                    anchors.verticalCenter: parent.verticalCenter
                }
            }
        }

        // Credits pill: error ≤0 · warning <600 · base/70 otherwise.
        // Shows the TOTAL balance (credit + bonus) — the same sum the start
        // gate and the server's total_credits() use, so the number matches
        // its own color thresholds and the tooltip.
        Rectangle {
            id: credPill
            readonly property double totalCredits: Auth.creditBalance + Auth.bonusBalance
            visible: Session.isActive
            height: 24
            width: credRow.implicitWidth + 16
            radius: Theme.radiusFull
            color: credPill.totalCredits <= 0 ? Colors.errorFaintBg
                 : credPill.totalCredits < Constants.lowCreditThreshold ? Colors.warningFaintBg
                 : Colors.base70
            border.color: credPill.totalCredits <= 0 ? Colors.statusError40
                 : credPill.totalCredits < Constants.lowCreditThreshold ? Colors.statusWarning30
                 : Colors.surfaceBorder
            border.width: 1

            Row {
                id: credRow
                anchors.centerIn: parent
                spacing: 5
                Hexagon {
                    size: 9
                    lineWidth: 0
                    fillColor: credPill.totalCredits <= 0 ? Colors.statusError
                             : credPill.totalCredits < Constants.lowCreditThreshold ? Colors.statusWarning
                             : Colors.accent70
                    anchors.verticalCenter: parent.verticalCenter
                }
                Text {
                    text: credPill.totalCredits.toLocaleString(Qt.locale(I18n.uiLocaleName()), 'f', 0)
                    color: credPill.totalCredits <= 0 ? Colors.statusError
                         : credPill.totalCredits < Constants.lowCreditThreshold ? Colors.statusWarning
                         : Colors.textSecondary
                    font.pixelSize: Theme.fontMonoTiny.pixelSize
                    font.weight: Font.Bold
                    font.family: Theme.fontMono.family
                    anchors.verticalCenter: parent.verticalCenter
                }
            }

            MouseArea {
                id: credPillMa
                anchors.fill: parent
                cursorShape: Qt.PointingHandCursor
                onClicked: App.openBuyCredits()
                hoverEnabled: true
            }
            Tooltip {
                anchors.top: parent.bottom
                anchors.topMargin: 6
                anchors.horizontalCenter: parent.horizontalCenter
                text: qsTr("%1 CREDITS · BURNS %2/SEC").arg(Number(Auth.creditBalance + Auth.bonusBalance).toFixed(0)).arg(Session.creditsPerSecond.toFixed(0))
                shown: credPillMa.containsMouse
            }
        }
    }

    // ── "OBS Stream Active" chip (bottom-right while streaming) ──────
    // Paused keeps the chip visible in warning colors so the paused state
    // is discoverable from the stage, not only from the ActionBar label.
    Rectangle {
        id: obsChip
        readonly property bool obsPaused: StreamServer.running && StreamServer.paused
        visible: StreamServer.running
        anchors.bottom: parent.bottom
        anchors.right: parent.right
        anchors.bottomMargin: Theme.spacingLg
        anchors.rightMargin: Theme.spacingLg
        height: 24
        width: obsRow.implicitWidth + 16
        radius: Theme.radiusFull
        color: obsChip.obsPaused ? Colors.warningFaintBg : Colors.statusSuccess10
        border.color: obsChip.obsPaused ? Colors.statusWarning30 : Colors.successFaintBorder
        border.width: 1
        z: Theme.zLocal7_5 // above connecting overlay (6) and idle state (4)

        Row {
            id: obsRow
            anchors.centerIn: parent
            spacing: 6
            Rectangle {
                width: 6; height: 6; radius: Theme.radiusXl
                color: obsChip.obsPaused ? Colors.statusWarning : Colors.statusSuccess
                anchors.verticalCenter: parent.verticalCenter
            }
            Text {
                text: obsChip.obsPaused ? qsTr("OBS PAUSED") : qsTr("OBS STREAM ACTIVE")
                color: obsChip.obsPaused ? Colors.statusWarning : Colors.statusSuccess
                font.pixelSize: Theme.fontMonoTiny.pixelSize
                font.family: Theme.fontMono.family
                font.capitalization: Font.AllUppercase
                font.letterSpacing: 1.5
                anchors.verticalCenter: parent.verticalCenter
            }
        }
    }

    // ── Double-click hint (hidden while live/warmup; 12px ext glyph) ─
    Row {
        readonly property bool warm: Session.connectionStatus === "connecting"
                                     || Session.reconnecting
        visible: !Session.isActive && !warm
        anchors.top: parent.top
        anchors.right: parent.right
        anchors.topMargin: Theme.spacingMd
        anchors.rightMargin: Theme.spacingLg
        spacing: 6
        opacity: root.hovered ? 0.4 : 0
        z: Theme.zLocal11
        Text {
            text: qsTr("DOUBLE-CLICK")
            color: Colors.white
            font.pixelSize: Theme.fontMicro.pixelSize
            font.family: Theme.fontMono.family
            font.capitalization: Font.AllUppercase
            font.letterSpacing: 1.5
            anchors.verticalCenter: parent.verticalCenter
        }
        Icon {
            name: "external-link"
            size: 12
            color: Colors.white
            anchors.verticalCenter: parent.verticalCenter
        }
    }

    // ── Idle empty state (opaque bg + gradient icon disc + kbd hint) ──
    Item {
        anchors.fill: parent
        // Electron: empty/swap-only state — camera-off now renders the
        // camera-error pill instead of this content.
        visible: !Session.isActive && (!CameraCtrl.isActive || !Config.showCameraBeforeSwap)
        z: Theme.zLocal4
        // Minimum-width idle compaction: shrink the monogram and drop the
        // keyboard-hint row so the empty state fits a minimum-size stage.
        readonly property bool idleCompact: width < Theme.compactChromeBelow

        Rectangle { anchors.fill: parent; color: Colors.surfaceBase }

        // Premium honeycomb behind the idle state (dual scale + glow + feature hex)
        Honeycomb {
            anchors.fill: parent
            cellSize: Theme.honeycombCellLg
            cellSize2: Theme.honeycombCellLg * 3
            cellSize2Alpha: 0.4
            lineColor: Colors.honeycombLineFaint
            highlightCells: ["3,2", "4,2", "3,3", "5,3", "4,4"]
            opacity: Theme.honeycombIdleOpacity
            focusX: width / 2
            focusY: height / 2
            fadeRadius: Math.max(width, height) * 0.8
            sparkleEvery: 23
            sparkleAlpha: 0.07
            emphasisEvery: 7
            constellationEvery: 53
            constellationAlpha: 0.2
            featureHex: Math.min(width, height) * 0.42
            featureHexAlpha: 0.5
        }

        Column {
            anchors.centerIn: parent
            spacing: parent.idleCompact ? Theme.spacingMd : Theme.padSection
            width: Math.min(320, parent.width - 48)

            // Brand cell: the approved emblem inside the hex sculpture (shared component)
            HexSculpture {
                size: parent.parent.idleCompact ? 96 : 148
                illuminated: false
                anchors.horizontalCenter: parent.horizontalCenter
            }

            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                text: qsTr("YOUR STAGE IS READY")
                color: Colors.textPrimary
                font: Theme.fontHeading
            }

            Text {
                anchors.horizontalCenter: parent.horizontalCenter
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.WordWrap
                text: qsTr("PICK A CHARACTER IN THE WORKSHOP, THEN START THE SWAP.")
                color: Colors.textMuted
                font.pixelSize: Theme.fontMono.pixelSize
                lineHeight: 1.4
            }

            Row {
                visible: !parent.parent.idleCompact // hidden in minimum-width compaction
                anchors.horizontalCenter: parent.horizontalCenter
                spacing: 6
                Text {
                    text: qsTr("PRESS")
                    color: Colors.textMuted
                    font.pixelSize: Theme.fontMono.pixelSize
                    anchors.verticalCenter: parent.verticalCenter
                }
                Rectangle {
                    height: 24
                    width: beginChip.implicitWidth + 14
                    radius: Theme.radiusFull
                    color: Colors.accent12
                    border.color: Colors.accent30
                    border.width: 1
                    anchors.verticalCenter: parent.verticalCenter
                    Text {
                        id: beginChip
                        anchors.centerIn: parent
                        text: qsTr("BEGIN SWAP")
                        color: Colors.accentHover
                        font.pixelSize: Theme.fontMonoTiny.pixelSize
                        font.family: Theme.fontMono.family
                        font.weight: Font.Bold
                        font.letterSpacing: 1.2
                    }
                }
                Text {
                    text: qsTr("TO TRANSFORM")
                    color: Colors.textMuted
                    font.pixelSize: Theme.fontMono.pixelSize
                    anchors.verticalCenter: parent.verticalCenter
                }
            }
        }
    }

    // ── Corner brackets — FLUSH at corners, 2px arms ────────────────
    // idle: white/15 · warming: accent/45 · live: accent · error: error/70
    readonly property color bracketColor: Session.connectionStatus === "error" ? Colors.statusError60
        : Session.isActive
          ? (Session.connectionStatus === "connecting" || Session.reconnecting
             ? Colors.accent45 : Colors.accent)
        : Colors.white15
    CornerTicks {
        anchors.fill: parent
        inset: 8
        tickSize: 16
        thickness: 2
        color: root.bracketColor
        z: Theme.zLocal10
    }

    // ── Connecting overlay (Electron: camera behind bg-black/50 + spinner) ──
    // Visible for connecting · reconnecting · live-but-no-frames-yet.
    Item {
        id: connectingOverlay
        anchors.fill: parent
        visible: Session.isActive
            && (Session.connectionStatus === "connecting"
                || Session.reconnecting
                || ((Session.connectionStatus === "connected"
                     || Session.connectionStatus === "generating")
                    && !Session.hasFrames))
        z: Theme.zLocal6

        // Electron: frozen last camera frame behind the scrim. Capture only
        // when the overlay appears (or the camera becomes ready); repeated
        // data-URL replacement causes a visible flash on slow renderers.
        Image {
            id: freezeImg
            anchors.fill: parent
            source: ""
            fillMode: Image.PreserveAspectCrop
            asynchronous: true
            visible: freezeImg.source.toString().length > 0
            // Constant decode cap — a width/height binding here re-decoded the
            // snapshot on every resize step. The snapshot is ≤640px anyway.
            sourceSize: Qt.size(640, 640)
        }
        function refreshFrozenFrame() {
            if (CameraCtrl.isActive)
                freezeImg.source = CameraCtrl.snapshotDataUrl(640)
        }
        // Snapshot immediately when the overlay appears — no blank stage for
        // the first 500 ms while connecting, and no 2 fps flashing afterward.
        onVisibleChanged: {
            if (visible)
                refreshFrozenFrame()
        }
        Connections {
            target: CameraCtrl
            function onIsActiveChanged() {
                if (connectingOverlay.visible && CameraCtrl.isActive)
                    connectingOverlay.refreshFrozenFrame()
            }
        }

        Rectangle { anchors.fill: parent; color: Colors.scrim } // bg-black/50

        // Glass card: spinner disc + status line + no-billing pill.
        // EXPLICIT geometry on both axes (clamped to the stage): a plain
        // Rectangle does not adopt implicitHeight, so without height the
        // card collapsed to a zero-height sliver.
        Rectangle {
            anchors.centerIn: parent
            width: Math.min(cardCol.implicitWidth + 40, parent.width - 48)
            height: Math.min(cardCol.implicitHeight + 32, parent.height - 48)
            radius: Theme.radiusLg
            color: Colors.surfaceOverlay
            border.color: Colors.surfaceBorder
            border.width: 1
            clip: true

            // Faint honeycomb wash (signature texture on overlay cards)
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
            }

            Column {
                id: cardCol
                anchors.centerIn: parent
                spacing: Theme.gapCard

                Item {
                    width: 48; height: 48
                    anchors.horizontalCenter: parent.horizontalCenter
                    Hexagon {
                        anchors.centerIn: parent
                        size: 48
                        lineWidth: 1.5
                        lineColor: Colors.accent30
                        fillColor: Colors.accent12
                    }
                    Spinner {
                        anchors.centerIn: parent
                        size: 22
                        running: true
                        color: Colors.accentHover
                    }
                }

                Text {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: Session.reconnecting
                          ? qsTr("RECONNECTING…") : qsTr("CONNECTING…")
                    color: Colors.textPrimary
                    font.pixelSize: Theme.fontSmall.pixelSize
                    font.weight: Font.Bold
                }

                Rectangle {
                    height: 20
                    width: noCredLbl.implicitWidth + 12
                    radius: Theme.radiusFull
                    anchors.horizontalCenter: parent.horizontalCenter
                    color: Colors.transparent
                    border.color: Colors.surfaceBorder
                    border.width: 1
                    Text {
                        id: noCredLbl
                        anchors.centerIn: parent
                        text: qsTr("NO CREDITS USED YET")
                        color: Colors.textMuted
                        font.pixelSize: Theme.fontMicro.pixelSize
                        font.family: Theme.fontMono.family
                        font.letterSpacing: 1.2
                    }
                }
            }
        }
    }

    // ── Error overlay (Electron: bg-black/70 + panel-premium 340px) ──
    property bool errorDismissed: false
    // True when the current error is a connection/engine failure (not a
    // billing/other error) — drives the network hint, the "No credits charged"
    // pill and the support link, replacing the old statusText prefix sniffing.
    readonly property bool isConnError: Session.errorKind === SessionManager.ErrorKind.Connection
        || Session.errorKind === SessionManager.ErrorKind.Stall
        || Session.errorKind === SessionManager.ErrorKind.NoOutput
    Connections {
        target: Session
        function onConnectionStatusChanged() {
            if (Session.status === SessionManager.Error
                || Session.status === SessionManager.InsufficientCredits)
                root.errorDismissed = false
        }
    }

    Item {
        anchors.fill: parent
        // InsufficientCredits is a terminal error state (stopSession keeps it)
        // — it needs the same stage overlay, or the stage silently shows the
        // idle/camera art while the session is dead.
        visible: (Session.status === SessionManager.Error
                  || Session.status === SessionManager.InsufficientCredits)
                 && !root.errorDismissed
        z: Theme.zLocal8

        Rectangle { anchors.fill: parent; color: Colors.scrimHeavy } // bg-black/70

        // panel-premium card
        Rectangle {
            anchors.centerIn: parent
            width: Math.min(340, parent.width - 48)
            // Clamp height too: long translated/server statusText must not
            // push the action buttons out of the clipped stage.
            height: Math.min(errCol.implicitHeight + 48, parent.height - 48)
            radius: Theme.radiusLg
            color: Colors.surfaceOverlay
            border.color: Colors.surfaceBorder
            border.width: 1
            clip: true

            // Faint honeycomb wash (signature texture on overlay cards)
            Honeycomb {
                anchors.fill: parent
                cellSize: Theme.honeycombCell
                lineColor: Colors.honeycombLineFaint
                opacity: 0.5
            }

            // top hairline (solid)
            Rectangle {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                height: 1
                color: Colors.white10
            }

            // Scrollable content: the card height is clamped to the stage,
            // so a long translated statusText must scroll instead of pushing
            // the action buttons out of the clipped card. The card itself is
            // sized content+48, so 24px top/bottom insets keep the column
            // visually centered whenever the clamp does not kick in.
            Flickable {
                id: errFlick
                anchors.fill: parent
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                contentWidth: width
                contentHeight: errCol.implicitHeight + 2 * Theme.spacingXl
                ScrollBar.vertical: StyledScrollBar { thin: true }

            ColumnLayout {
                id: errCol
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.topMargin: Theme.spacingXl
                anchors.leftMargin: Theme.spacingXl
                anchors.rightMargin: Theme.spacingXl
                spacing: Theme.spacingMd

                // 44px error hexagon badge (bg-error/10 ring-error/20)
                Item {
                    width: 48; height: 48
                    Layout.alignment: Qt.AlignHCenter
                    Hexagon {
                        anchors.centerIn: parent
                        size: 48
                        lineWidth: 1.5
                        lineColor: Colors.statusError30
                        fillColor: Colors.errorFaintBg
                    }
                    Icon {
                        anchors.centerIn: parent
                        name: "alert-circle"
                        size: 20
                        color: Colors.statusError
                    }
                }

                Text {
                    Layout.fillWidth: true
                    Layout.alignment: Qt.AlignHCenter
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.WordWrap
                    text: Session.statusText.length ? Session.statusText : qsTr("SOMETHING WENT WRONG. PLEASE TRY AGAIN.")
                    textFormat: Text.PlainText // Session.statusText can carry server text — never rich text
                    color: Colors.textPrimary
                    font.pixelSize: Theme.fontUi.pixelSize
                    font.weight: Font.Bold
                }

                Text {
                    Layout.fillWidth: true
                    Layout.alignment: Qt.AlignHCenter
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.WordWrap
                    Layout.maximumWidth: 280
                    // errorKind-driven, never prose sniffing — under a
                    // non-English locale a regex on statusText silently fails.
                    visible: root.isConnError
                    text: qsTr("A VPN, FIREWALL, OR WORK/SCHOOL WIFI MAY BE BLOCKING IT. TRY ANOTHER NETWORK. OR SWITCH TO THE STANDARD ENGINE IN SETTINGS, WHICH WORKS ON MOST NETWORKS.")
                    color: Colors.textSecondary
                    font.pixelSize: Theme.fontMono.pixelSize
                }

                // "No credits charged" as a bordered pill (Electron)
                Rectangle {
                    // Electron: shown only for errors NOT caused by
                    // connection/engine failures (those never bill anyway).
                    visible: Session.statusText.length > 0 && !root.isConnError
                    Layout.alignment: Qt.AlignHCenter
                    height: 24
                    width: ncLbl.implicitWidth + 20
                    radius: Theme.radiusFull
                    color: Colors.transparent
                    border.color: Colors.surfaceBorder
                    border.width: 1
                    Text {
                        id: ncLbl
                        anchors.centerIn: parent
                        text: qsTr("NO CREDITS CHARGED")
                        color: Colors.textMuted
                        font.pixelSize: Theme.fontMonoTiny.pixelSize
                        font.family: Theme.fontMono.family
                    }
                }

                RowLayout {
                    Layout.alignment: Qt.AlignHCenter
                    Layout.topMargin: Theme.spacingXs
                    spacing: Theme.spacingSm

                    PrimaryButton {
                        // Out of credits: the primary action is topping up,
                        // not retrying a session that cannot start.
                        text: (Session.status === SessionManager.InsufficientCredits
                               && Session.errorKind === SessionManager.ErrorKind.Credits)
                              ? qsTr("TOP UP CREDITS")
                              : (Session.cooldownActive
                                 ? qsTr("TRY AGAIN IN %n SECOND", "Try again in %n seconds", Session.cooldownRemainingSec)
                                 : qsTr("TRY AGAIN"))
                        enabled: Session.status === SessionManager.InsufficientCredits
                                 || !Session.cooldownActive
                        onClicked: {
                            root.errorDismissed = true
                            if (Session.status === SessionManager.InsufficientCredits
                                && Session.errorKind === SessionManager.ErrorKind.Credits)
                                App.openBuyCredits()
                            else {
                                root.errorDismissed = false
                                App.toggleSwap()
                            }
                        }
                    }
                    GhostButton {
                        text: qsTr("DISMISS")
                        onClicked: root.errorDismissed = true
                    }
                }

                // Contact support link (non-connection errors — Electron Vm)
                Text {
                    visible: Session.statusText.length > 0 && !root.isConnError
                    Layout.alignment: Qt.AlignHCenter
                    Layout.topMargin: Theme.gapCard
                    text: qsTr("CONTACT SUPPORT")
                    color: supportLinkMa.containsMouse ? Colors.textPrimary : Colors.textSecondary
                    font.pixelSize: Theme.fontLabel.pixelSize
                    font.underline: true
                    MouseArea {
                        id: supportLinkMa
                        anchors.fill: parent
                        anchors.margins: -4
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: Backend.openExternal(Constants.urlSupport)
                    }
                }
            }
            } // errFlick
        }
    }
}
