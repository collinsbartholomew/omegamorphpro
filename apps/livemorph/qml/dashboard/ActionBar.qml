import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import LiveMorph

Rectangle {
    id: root

    property bool compact: false
    property var tourObs: quickRepeater.itemAt(1)
    readonly property bool reconnecting: Session.reconnecting
    readonly property bool cameraStarting: CameraCtrl.isStarting && !Session.isActive
    readonly property bool warmingUp: root.cameraStarting || (Session.isActive
        && (Session.connectionStatus === "connecting"
            || root.reconnecting
            || ((Session.connectionStatus === "connected" || Session.connectionStatus === "generating")
                && !Session.hasFrames)))
    readonly property string warmupText: {
        if (root.cameraStarting)
            return qsTr("Contacting engine")
        if (root.reconnecting)
            return qsTr("Reconnecting")
        var seconds = Session.elapsedSec
        if (seconds < 4)
            return qsTr("Contacting engine")
        if (seconds < 14)
            return qsTr("Warming character")
        return qsTr("First frames incoming")
    }
    readonly property bool actionable: Session.isActive || App.swapStartPending
        || (!Session.cooldownActive && Auth.isAuthenticated && CameraCtrl.isActive)
    // Same gate as SessionManager::startSession(): the server's bootstrap
    // minimum (when higher than rate×60) and the TOTAL balance (credit +
    // bonus — the server's total_credits() is exactly that sum).
    readonly property bool lowCredits: Auth.isAuthenticated && !Session.isActive
        && (Auth.creditBalance + Auth.bonusBalance) < Session.minCreditsToStart

    color: Colors.surfaceRaised
    implicitHeight: compact ? Theme.actionBarHeightCompact : Theme.actionBarHeight

    function formatNumber(value) {
        return Math.round(value).toLocaleString(Qt.locale(I18n.uiLocaleName()), "f", 0)
    }

    function elapsedText() {
        var seconds = Math.floor(Session.elapsedSec)
        var minutes = Math.floor(seconds / 60)
        var remainder = seconds % 60
        return (minutes < 10 ? "0" : "") + minutes + ":" + (remainder < 10 ? "0" : "") + remainder
    }

    function recordingElapsedText() {
        var seconds = Math.floor(Recording.elapsedMs / 1000)
        var minutes = Math.floor(seconds / 60)
        var remainder = seconds % 60
        return (minutes < 10 ? "0" : "") + minutes + ":" + (remainder < 10 ? "0" : "") + remainder
    }

    function activateSwap() {
        if (Session.isActive) {
            App.toggleSwap()
            return
        }
        if (!Auth.isAuthenticated) {
            App.notify(qsTr("Sign in to start a swap"), "warning")
            App.navigateTo("auth")
            return
        }
        if (!CameraCtrl.isActive) {
            App.notify(qsTr("Enable a camera before starting the swap"), "warning")
            // Preserve the device-picker workflow, but also retain the user's
            // swap intent. AppController starts RTC only after actual capture
            // readiness; selecting a device below retries the same start path.
            App.startSwap()
            App.openSettings()
            return
        }
        if (Session.cooldownActive) {
            App.notify(qsTr("Please wait %n second before trying again", "Please wait %n seconds before trying again", Session.cooldownRemainingSec), "warning")
            return
        }
        if (root.lowCredits) {
            App.notify(qsTr("You need at least %1 credits to start. Choose a top-up to continue.").arg(Math.ceil(Session.minCreditsToStart)), "warning")
            App.openBuyCredits()
            return
        }
        App.toggleSwap()
    }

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
        spacing: Theme.spacingLg

        RowLayout {
            Layout.preferredWidth: root.compact ? 196 : 244
            Layout.maximumWidth: 244
            Layout.fillHeight: true
            spacing: Theme.spacingMd

            IconButton {
                name: "settings"
                accessibleName: qsTr("Open settings")
                iconSize: Theme.iconMd
                width: 36
                height: 36
                Layout.alignment: Qt.AlignVCenter
                onClicked: App.openSettings()
            }

            Rectangle {
                Layout.preferredWidth: 1
                Layout.preferredHeight: 32
                color: Colors.surfaceBorder
            }

            HexBadge {
                                visible: !root.warmingUp
                size: 30
                iconName: Session.isActive ? "gauge" : "zap"
                iconSize: 14
                lineColor: Colors.accent20
                fillColor: Colors.accent06
                iconColor: Colors.textSecondary
                Layout.alignment: Qt.AlignVCenter
            }

            Spinner {
                visible: root.warmingUp
                running: root.warmingUp
                size: 24
                color: Colors.accent
                Layout.alignment: Qt.AlignVCenter
            }

            Column {
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignVCenter
                spacing: 3
                Text {
                    width: parent.width
                    text: Backend.updateDownloading ? qsTr("DOWNLOADING UPDATE")
                          : Backend.updateDownloadedPath.length > 0 ? qsTr("UPDATE READY")
                          : root.warmingUp ? root.warmupText
                          : Session.isActive && Session.hasFrames ? qsTr("SESSION COST")
                          : qsTr("ENGINE READY")
                    color: Colors.textMuted
                    font.family: Theme.fontMicro.family; font.pixelSize: Theme.fontMicro.pixelSize
                    font.capitalization: Font.AllUppercase
                    font.letterSpacing: 0.8
                    elide: Text.ElideRight
                }
                Text {
                    width: parent.width
                    text: Backend.updateDownloading ? Math.round(Backend.updateProgress) + "%"
                          : Backend.updateDownloadedPath.length > 0 ? qsTr("Open update folder")
                          : root.warmingUp ? qsTr("No credits used yet")
                          : Session.isActive && Session.hasFrames
                            ? qsTr("%1 cr").arg(root.formatNumber(Math.floor(Session.elapsedSec) * Session.creditsPerSecond))
                            : qsTr("%1 / %2 cr per sec").arg(Session.hdActive ? "HD" : "STANDARD").arg(Session.creditsPerSecond.toFixed(0))
                    color: Colors.textPrimary
                    font.family: Theme.fontSmall.family; font.pixelSize: Theme.fontSmall.pixelSize
                    font.weight: Font.Bold
                    elide: Text.ElideRight
                }
            }

            IconButton {
                visible: Backend.updateDownloading || Backend.updateDownloadedPath.length > 0
                name: Backend.updateDownloadedPath.length > 0 ? "folder-open" : "download"
                accessibleName: Backend.updateDownloadedPath.length > 0 ? qsTr("Open downloaded update folder") : qsTr("Update downloading")
                enabled: Backend.updateDownloadedPath.length > 0
                width: 32
                height: 32
                Layout.alignment: Qt.AlignVCenter
                onClicked: Backend.installUpdate()
            }

        }

        PrimaryButton {
            id: swapButton
            Layout.fillWidth: true
            Layout.maximumWidth: 400
            Layout.preferredHeight: 52
            Layout.alignment: Qt.AlignCenter
            cta: true
            iconName: Session.isActive ? "square" : "play"
            text: Session.isActive ? qsTr("Stop swap  %1").arg(root.elapsedText())
                  : Session.cooldownActive ? qsTr("Cooldown  %1s").arg(Session.cooldownRemainingSec)
                  : !Auth.isAuthenticated ? qsTr("Sign in to begin")
                  : root.cameraStarting ? qsTr("Contacting engine")
                  : !CameraCtrl.isActive ? qsTr("Enable camera to begin")
                  : root.lowCredits ? qsTr("Top up to begin swap")
                  : qsTr("Begin swap")
            stateBg: root.actionable ? undefined : Colors.surfaceElevated
            stateBorder: root.actionable ? undefined : Colors.surfaceBorder
            stateFg: root.actionable ? undefined : Colors.textSecondary
            onClicked: root.activateSwap()
            Tooltip {
                anchors.bottom: parent.top
                anchors.bottomMargin: 8
                anchors.horizontalCenter: parent.horizontalCenter
                text: Session.cooldownActive ? qsTr("The engine needs a short cooldown")
                      : !Auth.isAuthenticated ? qsTr("Sign in to start")
                      : !CameraCtrl.isActive ? qsTr("Turn on or connect a camera")
                      : root.lowCredits ? qsTr("Choose a credit pack to continue")
                      : Session.isActive ? qsTr("Stop the current swap") : qsTr("Start the live transformation")
                shown: parent.hovered
            }
        }

        Row {
            Layout.alignment: Qt.AlignVCenter
            spacing: Theme.spacingSm

            Repeater {
                id: quickRepeater
                // STATIC model (keys + static icons only). All dynamic state
                // (label/active/icon) is computed inside the delegate from the
                // key — a binding-array model re-evaluated on every state
                // change and rebuilt the delegates, which replaced the items
                // and made the tourObs anchor (itemAt(1)) jump mid-tour.
                model: [
                    { key: "record", icon: "record" },
                    { key: "obs", icon: "radio" },
                    { key: "preview", icon: "eye" },
                    { key: "popout", icon: "external-link" }
                ]

                delegate: Button {
                    id: quickButton
                    required property var modelData
                    required property int index
                    readonly property bool isRec: modelData.key === "record"
                    readonly property bool isObs: modelData.key === "obs"
                    readonly property bool active: isRec ? Recording.isRecording
                                             : isObs ? StreamServer.running : false
                    readonly property string iconName: isRec ? (Recording.isRecording ? "square" : "record")
                                                             : modelData.icon
                    readonly property string label: isRec
                            ? (Recording.transitioning ? qsTr("WORK")
                               : Recording.isRecording ? root.recordingElapsedText() : qsTr("REC"))
                            : isObs ? (StreamServer.running
                                       ? (StreamServer.paused ? qsTr("PAUSED") : qsTr("LIVE"))
                                       : qsTr("OBS"))
                            : modelData.key === "preview" ? qsTr("PREVIEW") : qsTr("POPOUT")
                    width: 64
                    height: 52
                    hoverEnabled: true
                    enabled: !isRec || !Recording.transitioning
                    Accessible.name: isRec ? qsTr("Toggle recording")
                             : isObs ? qsTr("Pause or resume OBS stream output")
                             : modelData.key === "preview" ? qsTr("Open preview window") : qsTr("Open popout window")
                    onClicked: {
                        if (isRec) {
                            if (Recording.isRecording)
                                Recording.stopRecording()
                            else
                                Recording.startRecording(Session.activeCharacterId)
                        } else if (isObs) {
                            // Tri-state: start → pause → resume. Stopping the
                            // server entirely stays in Settings (Stop output).
                            if (!StreamServer.running)
                                StreamServer.start()
                            else if (StreamServer.paused)
                                StreamServer.resume()
                            else
                                StreamServer.pause()
                        } else if (modelData.key === "preview") {
                            App.previewRequested()
                        } else {
                            App.popoutRequested()
                        }
                    }
                    background: Rectangle {
                        // Static pressed state (no animation — motion is banned
                        // project-wide): pressed beats hover, active beats both.
                        color: quickButton.active ? (quickButton.isRec ? Colors.statusError10 : Colors.statusSuccess10)
                             : quickButton.pressed ? Colors.overlay60
                             : quickButton.hovered ? Colors.surfaceElevated : Colors.surfaceBase
                        border.color: quickButton.active ? (quickButton.isRec ? Colors.statusError40 : Colors.successFaintBorder)
                                    : quickButton.pressed ? Colors.surfaceBorderStrong
                                    : quickButton.activeFocus ? Colors.accent : Colors.surfaceBorderSubtle
                        border.width: 1
                        radius: Theme.radiusMd
                        FocusRing { shown: quickButton.activeFocus; ringRadius: Theme.radiusMd }
                    }
                    contentItem: Column {
                        anchors.centerIn: parent
                        spacing: 5
                        Icon {
                            anchors.horizontalCenter: parent.horizontalCenter
                            name: quickButton.iconName
                            size: 18
                            color: quickButton.active ? quickButton.isRec ? Colors.statusError : Colors.statusSuccess
                                 : quickButton.pressed ? Colors.textPrimary
                                 : quickButton.hovered ? Colors.textPrimary : Colors.textMuted
                        }
                        Text {
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: quickButton.label
                            color: quickButton.active ? quickButton.isRec ? Colors.statusError : Colors.statusSuccess
                                 : quickButton.pressed ? Colors.textPrimary
                                 : quickButton.hovered ? Colors.textPrimary : Colors.textMuted
                            font.family: Theme.fontMicro.family; font.pixelSize: Theme.fontMicro.pixelSize
                            font.weight: Font.Bold
                            font.letterSpacing: 0.6
                        }
                    }
                    Tooltip {
                        anchors.bottom: parent.top
                        anchors.bottomMargin: 8
                        anchors.horizontalCenter: parent.horizontalCenter
                        text: quickButton.isRec ? Recording.isRecording ? qsTr("Stop recording (F12)") : qsTr("Start recording (F12)")
                              : quickButton.isObs
                                ? (!StreamServer.running ? qsTr("Start OBS stream output")
                                   : StreamServer.paused ? qsTr("Resume OBS stream output")
                                   : qsTr("Pause OBS stream output · %1").arg(StreamServer.urlDisplay))
                              : modelData.key === "preview" ? qsTr("Open a clean preview window") : qsTr("Pop out the live stage")
                        shown: quickButton.hovered
                    }
                }
            }
        }
    }
}
