import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtMultimedia
import LiveMorph

/**
 * Picture-in-picture of local camera (Electron f1/d1 ground truth):
 *   rounded-sm(4) + shadow-depth-lg · top-LEFT camera chip (name + chevron,
 *   px-1.5 py-0.5 rounded-sm bg-surface-base/70 border) replaces the INPUT
 *   pill whenever cameras exist · drag + 4-corner snap (bounds = the STAGE
 *   BOX because Dashboard parents this inside stageBox) · pip-enter ·
 *   INPUT LOST = full scrim + centered bordered box + alert icon ·
 *   first-swap-forced "always".
 *
 * Z ladder inside the PiP: video 0 < input-lost scrim 2 < corner ticks 3 <
 * INPUT pill 4 < camera chip 5 — the chip stays visible and clickable over
 * the lost scrim so the camera can still be switched when input is lost.
 * Against the stage the PiP sits at Theme.zPip, except while a stage error
 * overlay is up: then it drops below the stage so it never paints over the
 * stage's error card (per the Theme.zPip contract).
 */
Rectangle {
    id: root
    radius: Theme.radiusMd
    color: Colors.black
    clip: true
    border.color: root.inputLost ? Colors.statusError : Colors.surfaceBorder
    border.width: root.inputLost ? 2 : 1
    z: (Session.connectionStatus === "error"
        || Session.connectionStatus === "insufficient_credits")
       ? Theme.zUnder : Theme.zPip

    // (Shadow layers removed project-wide — flat design; the PiP reads via
    // its 1px border only.)

    readonly property bool camPopupOpen: pipCamPopup.visible
    function closeCamPopup() {
        if (pipCamPopup.visible)
            pipCamPopup.close()
    }

    // Visibility policy (Electron): FORCED "always" until the first
    // completed swap; "always" shows whenever the camera runs;
    // "whileSwapping" shows through connect/warm/live; "never" hides.
    // Plain property (a binding here would be destroyed by the imperative
    // write in onFramesChanged below). Loaded once on completion.
    property bool firstSwapDone: false
    Component.onCompleted: {
        var v = Config.value("session/firstSwapDone", false)
        firstSwapDone = (v === true || v === "true")
    }
    readonly property string pipPolicy: Config.pipVisibility || "whileSwapping"
    visible: {
        if (!CameraCtrl.isActive) return !firstSwapDone || pipPolicy === "always"
        if (!firstSwapDone) return true // Electron: forced until first swap
        if (pipPolicy === "never") return false
        if (pipPolicy === "always") return true
        return Session.isActive || Session.connectionStatus === "connecting"
    }

    // Mark first-swap-done ONCE when decoded frames flow — the plain JS
    // guard stops the per-frame QSettings write + configChanged storm.
    Connections {
        target: Session
        function onFramesChanged() {
            if (Session.framesProcessed > 0 && !root.firstSwapDone) {
                Config.setValue("session/firstSwapDone", true)
                root.firstSwapDone = true
            }
        }
    }

    opacity: visible ? 1 : 0

    // Input-lost watchdog: no live frames for 1.5s (or camera off) → lost state
    property bool inputLost: false
    Timer {
        running: root.visible
        interval: 500
        repeat: true
        onTriggered: {
            // camera off counts as lost too (timer no longer stops on camera loss)
            const stale = !CameraCtrl.isActive
                || CameraCtrl.lastFrameMs <= 0
                || (Date.now() - CameraCtrl.lastFrameMs > 1500)
            root.inputLost = stale
        }
    }

    // Keyboard docking (in addition to drag + corner snap): when the PiP
    // has focus, the arrow keys dock it to the matching stage edge/corner —
    // Left/Right pick the horizontal side, Up/Down the vertical side.
    activeFocusOnTab: true
    Accessible.focusable: true
    Accessible.name: qsTr("Camera preview. Drag or use arrow keys to dock to a stage corner.")
    Keys.onPressed: function(event) {
        const pw = parent ? parent.width : 0
        const ph = parent ? parent.height : 0
        if (pw <= 0 || ph <= 0) return
        const cx = root.x + root.width / 2
        const cy = root.y + root.height / 2
        let left = cx < pw / 2
        let top = cy < ph / 2
        if (event.key === Qt.Key_Left) left = true
        else if (event.key === Qt.Key_Right) left = false
        else if (event.key === Qt.Key_Up) top = true
        else if (event.key === Qt.Key_Down) top = false
        else return
        root.dockToCorner(left, top)
        event.accepted = true
    }

    // Drag + corner snap (Electron h1): grab, live-translate, snap on release.
    // Bounds = the parent (stageBox) — clamped in both axes.
    MouseArea {
        id: dragMa
        anchors.fill: parent
        z: Theme.zLocal0
        focus: true // click focuses the PiP so arrow-key docking works after a grab
        cursorShape: Qt.SizeAllCursor
        property point dragStart
        property point pressPos
        onPressed: function(mouse) {
            pressPos = Qt.point(mouse.x, mouse.y)
            dragStart = Qt.point(root.x, root.y)
            closeCamPopup() // a stale picker must not float over the stage mid-drag
        }
        onPositionChanged: function(mouse) {
            if (pressed) {
                // Clear ALL four anchor edges before writing x/y — leaving
                // right/bottom set after a corner snap conflicts on drag.
                root.anchors.left = undefined
                root.anchors.top = undefined
                root.anchors.right = undefined
                root.anchors.bottom = undefined
                const pw = root.parent ? root.parent.width : 0
                const ph = root.parent ? root.parent.height : 0
                root.x = Math.max(0, Math.min(pw - root.width, dragStart.x + mouse.x - pressPos.x))
                root.y = Math.max(0, Math.min(ph - root.height, dragStart.y + mouse.y - pressPos.y))
            }
        }
        onReleased: snapToNearestCorner()
    }

    VideoOutput {
        id: pipOut
        anchors.fill: parent
        anchors.margins: 1
        z: Theme.zLocal0
        fillMode: VideoOutput.PreserveAspectCrop
        transform: Scale {
            origin.x: pipOut.width / 2
            xScale: CameraCtrl.mirrored ? -1 : 1
        }
        // Bind the MIRROR sink via the C++ helper — VideoOutput.videoSink is
        // read-only from QML (AOT verified); direct assignment errors out.
        function refreshBank() {
            if (visible)
                CameraCtrl.bindMirrorVideoOutput(pipOut)
        }
        onVisibleChanged: pipOut.refreshBank()
        Component.onCompleted: pipOut.refreshBank()
    }

    // Corner brackets on the PiP frame (hex-tech framing, state-colored) —
    // above the lost scrim so the frame stays readable over it.
    CornerTicks {
        anchors.fill: parent
        inset: 4
        tickSize: 10
        thickness: 2
        color: root.inputLost ? Colors.statusError60 : Colors.white35
        z: Theme.zLocal3
    }

    // INPUT pill (Electron: when no camera exists but "always" wants the PIP)
    Rectangle {
        visible: !CameraCtrl.isActive && pipPolicy === "always"
        anchors.left: parent.left
        anchors.top: parent.top
        anchors.margins: Theme.spacingSm
        height: 18
        width: inputPillLbl.implicitWidth + Theme.spacingMd
        radius: Theme.radiusSm
        color: Colors.base70 // surface-base/70
        border.color: Colors.surfaceBorder
        border.width: 1
        z: Theme.zLocal4
        Text {
            id: inputPillLbl
            anchors.centerIn: parent
            text: qsTr("INPUT")
            color: Colors.textSecondary
            font.pixelSize: Theme.fontMonoTiny.pixelSize
            font.family: Theme.fontMono.family
            font.letterSpacing: 1.2
        }
    }

    // Top-LEFT camera chip (Electron: replaces the INPUT pill whenever
    // cameras exist; shows the camera NAME + chevron; click = picker).
    // Sits ABOVE the input-lost scrim so the picker stays reachable, is
    // keyboard-focusable (Space/Return/Enter toggles the picker) with a
    // FocusRing and a Button role, and the MouseArea grows past the 20px
    // chip to a ≥36px hit target.
    Rectangle {
        id: camChip
        visible: CameraCtrl.currentDeviceName.length > 0
        anchors.left: parent.left
        anchors.top: parent.top
        anchors.margins: Theme.spacingSm
        height: 20
        width: camChipRow.implicitWidth + Theme.spacingMd
        radius: Theme.radiusFull
        color: chipMa.containsMouse && chipMa.enabled ? Colors.base40 : Colors.base70 // base/70 → hover wash
        border.color: chipMa.containsMouse && chipMa.enabled ? Colors.surfaceBorderStrong : Colors.surfaceBorder
        border.width: 1
        opacity: chipMa.enabled ? 1.0 : 0.5
        z: Theme.zLocal5

        activeFocusOnTab: true
        Accessible.role: Accessible.Button
        Accessible.name: CameraCtrl.currentDeviceName.length > 0
                         ? CameraCtrl.currentDeviceName : qsTr("INPUT")
        Accessible.focusable: true
        function togglePopup() {
            if (!chipMa.enabled) return
            pipCamPopup.visible ? pipCamPopup.close() : pipCamPopup.open()
        }
        Keys.onReturnPressed: function(event) { camChip.togglePopup(); event.accepted = true }
        Keys.onSpacePressed: function(event) { camChip.togglePopup(); event.accepted = true }
        Keys.onEnterPressed: function(event) { camChip.togglePopup(); event.accepted = true }

        FocusRing {
            shown: camChip.activeFocus && chipMa.enabled
            ringRadius: Theme.radiusFull
        }

        Row {
            id: camChipRow
            anchors.centerIn: parent
            spacing: Theme.spacingXs
            Icon {
                name: "video"
                size: 11
                color: chipMa.containsMouse && chipMa.enabled ? Colors.textPrimary : Colors.textSecondary
                anchors.verticalCenter: parent.verticalCenter
            }
            Text {
                text: CameraCtrl.currentDeviceName
                width: 72 // Electron max-w — keeps the chip inside the PiP at min width
                elide: Text.ElideRight
                color: chipMa.containsMouse && chipMa.enabled ? Colors.textPrimary : Colors.textSecondary
                font.pixelSize: Theme.fontMonoTiny.pixelSize
                font.family: Theme.fontMono.family
                anchors.verticalCenter: parent.verticalCenter
            }
            Icon {
                name: "chevron-down"
                size: 11
                color: Colors.textMuted50
                rotation: pipCamPopup.visible ? 180 : 0
                anchors.verticalCenter: parent.verticalCenter
            }
        }

        MouseArea {
            id: chipMa
            anchors.fill: parent
            anchors.margins: -Theme.spacingSm // ≥36px hit target on the 20px chip
            hoverEnabled: true
            // No camera switching mid-swap (restarts the pipeline → frame gap)
            enabled: !Session.isActive
            cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
            onClicked: camChip.togglePopup()
        }

        Popup {
            id: pipCamPopup
            focus: true
            // Open away from the nearest stage edge, then CLAMP into the
            // stage box on both axes: a PiP docked at the right/bottom edge
            // must not push the picker off-stage (clipped/unusable).
            // (The Popup is a child of the chip, so x/y are chip-relative.)
            x: {
                const pw = root.parent ? root.parent.width : 0
                const ox = root.x + camChip.x
                return Math.max(-ox + Theme.spacingXs,
                                Math.min(pw - ox - width - Theme.spacingXs, 0))
            }
            y: {
                const ph = root.parent ? root.parent.height : 0
                const oy = root.y + camChip.y
                const preferDown = root.y + root.height / 2 < ph / 2
                const yy = preferDown ? root.height + Theme.spacingSm : -height - Theme.spacingSm
                return Math.max(-oy + Theme.spacingXs,
                                Math.min(ph - oy - height - Theme.spacingXs, yy))
            }
            width: Math.min(260, (root.parent ? root.parent.width : 260) - 2 * Theme.spacingXs)
            // Count-based height: ColumnLayout+Repeater implicitHeight is 0.
            // Clamped to the stage so a tiny stage never clips the picker.
            height: {
                const ph = root.parent ? root.parent.height : 300
                const n = CameraCtrl.availableDevices.length
                const content = 26 + n * 34 + Math.max(0, n - 1) * 2 + 16
                return Math.max(48, Math.min(Math.min(300, content), ph - 2 * Theme.spacingXs))
            }
            padding: Theme.spacingSm
            closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside
            background: Rectangle {
                color: Colors.surfaceOverlay
                border.color: Colors.surfaceBorder
                border.width: 1
                radius: Theme.radiusMd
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
                id: pipCamCol
                anchors.fill: parent
                spacing: 2

                // Header eyebrow
                Text {
                    Layout.leftMargin: Theme.spacingXs
                    Layout.topMargin: 2
                    Layout.bottomMargin: 2
                    text: qsTr("CAMERA SOURCE")
                    color: Colors.textMuted
                    font.family: Theme.fontMono.family
                    font.pixelSize: Theme.fontMicro.pixelSize
                    font.weight: Font.Bold
                    font.letterSpacing: 1.2
                }

                Flickable {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    contentHeight: devCol.implicitHeight
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds
                    ScrollBar.vertical: StyledScrollBar { thin: true }
                    ColumnLayout {
                        id: devCol
                        width: parent.width
                        spacing: 2
                Repeater {
                    model: CameraCtrl.availableDevices
                    delegate: Rectangle {
                        id: pipDevRow
                        required property string modelData
                        required property int index
                        Layout.fillWidth: true
                        height: 30
                        radius: Theme.radiusSm
                        color: pdMa.containsMouse || pipDevRow.activeFocus ? Colors.surfaceOverlay
                             : (CameraCtrl.currentDeviceName === modelData ? Colors.accent10 : Colors.transparent)
                        // Keyboard: each device row is a button (popup has focus)
                        activeFocusOnTab: true
                        Accessible.role: Accessible.Button
                        Accessible.focusable: true
                        Accessible.name: qsTr("Camera: %1").arg(modelData)
                        function pick() {
                            CameraCtrl.selectDevice(CameraCtrl.deviceIdAt(index))
                            pipCamPopup.close()
                        }
                        Keys.onReturnPressed: function(event) { pipDevRow.pick(); event.accepted = true }
                        Keys.onSpacePressed: function(event) { pipDevRow.pick(); event.accepted = true }
                        Keys.onEnterPressed: function(event) { pipDevRow.pick(); event.accepted = true }
                        FocusRing {
                            shown: pipDevRow.activeFocus
                            ringRadius: Theme.radiusSm
                        }
                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: Theme.spacingSm
                            spacing: Theme.spacingSm
                            Hexagon {
                                size: 7
                                lineWidth: 0
                                fillColor: CameraCtrl.currentDeviceName === modelData ? Colors.accent
                                     : Colors.textMuted30
                            }
                            Text {
                                text: modelData
                                color: CameraCtrl.currentDeviceName === modelData ? Colors.textPrimary
                                             : (pdMa.containsMouse ? Colors.textPrimary : Colors.textSecondary)
                                font.pixelSize: Theme.fontLabel.pixelSize
                                elide: Text.ElideRight
                                Layout.fillWidth: true
                            }
                            Icon {
                                visible: CameraCtrl.currentDeviceName === modelData
                                name: "check"
                                size: 12
                                color: Colors.accentHover
                                emphasis: true
                            }
                        }
                        MouseArea {
                            id: pdMa
                            anchors.fill: parent
                            anchors.margins: -Theme.spacingXs // ≥38px hit on the 30px row
                            enabled: !Session.isActive
                            hoverEnabled: true
                            cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                            onClicked: pipDevRow.pick()
                        }
                    }
                    } // devCol
                } // Flickable
            }
        }
    }
    }

    // INPUT LOST (redesigned): full scrim + centered elevated card with icon
    // disc, bold title and a clear hint — reads as a state, not a debug box.
    // Below the camera chip (z 2 < 5) so the picker stays usable.
    Rectangle {
        visible: root.inputLost
        anchors.fill: parent
        color: Colors.scrimHeavy
        z: Theme.zLocal2

        Rectangle {
            id: lostCard
            anchors.centerIn: parent
            // Explicit geometry, clamped to the PiP on both axes so the card
            // can never overflow a small stage (PiP min ≈ 140×79).
            width: Math.min(parent.width - 2 * Theme.spacingMd, 260)
            height: Math.min(parent.height - 2 * Theme.spacingMd,
                             lostCol.implicitHeight + 2 * Theme.spacingMd)
            radius: Theme.radiusLg
            color: Colors.surfaceOverlay
            border.color: Colors.statusError40
            border.width: 1
            clip: true

            Column {
                id: lostCol
                anchors.centerIn: parent
                width: lostCard.width - 2 * Theme.spacingMd
                spacing: Theme.spacingSm
                Item {
                    width: 48; height: 48
                    anchors.horizontalCenter: parent.horizontalCenter
                    Hexagon {
                        anchors.centerIn: parent
                        size: 48
                        lineWidth: 1.5
                        lineColor: Colors.statusError40
                        fillColor: Colors.errorFaintBg
                    }
                    Icon {
                        anchors.centerIn: parent
                        name: "alert-circle"
                        size: 22
                        color: Colors.statusError
                        emphasis: true
                    }
                }
                Text {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: qsTr("INPUT LOST")
                    color: Colors.statusError
                    font.pixelSize: Theme.fontMono.pixelSize
                    font.weight: Font.Bold
                    font.family: Theme.fontMono.family
                    font.letterSpacing: 1.0
                }
                Text {
                    anchors.horizontalCenter: parent.horizontalCenter
                    width: parent.width
                    text: CameraCtrl.lastError.length > 0 ? CameraCtrl.lastError : qsTr("Check your camera in Settings")
                    textFormat: Text.PlainText
                    color: Colors.textSecondary
                    font.pixelSize: Theme.fontLabel.pixelSize
                    horizontalAlignment: Text.AlignHCenter
                    wrapMode: Text.WordWrap
                }
                // Retry: re-enumerate devices AND re-attempt start — a camera
                // that failed to start stays down after a bare refresh.
                Text {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: qsTr("Retry camera")
                    color: retryMa.containsMouse ? Colors.textPrimary : Colors.accentHover
                    font.pixelSize: Theme.fontLabel.pixelSize
                    font.underline: true
                    MouseArea {
                        id: retryMa
                        anchors.fill: parent
                        anchors.margins: -Theme.spacingSm // ≥36px hit on the link text
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            CameraCtrl.refreshDevices()
                            if (!CameraCtrl.isActive)
                                CameraCtrl.start()
                        }
                    }
                }
            }
        }
    }


    // Keep the PiP fully inside the stage box without moving it unless needed.
    function clampIntoBounds() {
        const pw = parent ? parent.width : 0
        const ph = parent ? parent.height : 0
        if (pw <= 0 || ph <= 0) return
        if (root.x < 0 || root.y < 0 || root.x + root.width > pw || root.y + root.height > ph)
            snapToNearestCorner()
    }

    function snapToNearestCorner() {
        const pw = parent ? parent.width : 0
        const ph = parent ? parent.height : 0
        if (pw <= 0 || ph <= 0) return
        const cx = root.x + root.width / 2
        const cy = root.y + root.height / 2
        root.dockToCorner(cx < pw / 2, cy < ph / 2)
    }

    // Dock to an explicit corner — shared by drag-release snap and the
    // arrow-key docking above.
    function dockToCorner(left, top) {
        root.anchors.right = undefined
        root.anchors.bottom = undefined
        root.anchors.left = left ? parent.left : undefined
        root.anchors.top = top ? parent.top : undefined
        root.anchors.right = !left ? parent.right : undefined
        root.anchors.bottom = !top ? parent.bottom : undefined
        root.anchors.margins = Theme.spacingLg // Electron top-4 = 16px inset
    }

    onVisibleChanged: if (visible) { inputLost = false; snapToNearestCorner() }
    // Re-clamp on ANY geometry change that can push the PiP out of the stage:
    // the stage box resizing (window resize) AND the PiP's own size changing
    // (Dashboard binds width/height to the stage box).
    onWidthChanged: if (visible) clampIntoBounds()
    onHeightChanged: if (visible) clampIntoBounds()
    Connections {
        function onWidthChanged() { if (root.visible) root.clampIntoBounds() }
        function onHeightChanged() { if (root.visible) root.clampIntoBounds() }
        target: root.parent
    }
}
