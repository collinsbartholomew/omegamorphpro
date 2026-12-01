import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Window
import LiveMorph

/**
 * Help drawer (Electron xo, ground truth):
 *   w-[480px] right panel-drawer · heading "Help"
 *   body: FAQ accordion, all rows keyboard-operable buttons
 *   footer: Contact support · Report a bug (clipboard) · Report content · Read AUP
 */
Item {
    id: root

    property bool open: false
    property int expandedIndex: 0
    property string bugReportFlash: ""
    property var previousFocus: null

    anchors.fill: parent
    visible: open
    z: Theme.zDrawer
    Accessible.role: Accessible.Dialog
    Accessible.name: qsTr("Help")

    onOpenChanged: {
        if (open) {
            expandedIndex = 0
            bugReportFlash = ""
            // Capture + move focus so keyboard-only users land on the drawer
            // chrome, and restore it on close.
            previousFocus = Window.window ? Window.window.activeFocusItem : null
            Qt.callLater(headerClose.forceActiveFocus)
        } else if (previousFocus) {
            var target = previousFocus
            previousFocus = null
            Qt.callLater(target.forceActiveFocus)
        }
    }
    // Keyboard dismissal (mouse users get the scrim click + X button).
    Keys.onEscapePressed: root.open = false



    // FAQ content (Electron order: swapMode, swapEngine, credits, obs,
    // blackPreview, signInFails, noCredits, midSessionDisconnect, refund,
    // dataPrivacy, contactSupport)
    readonly property var faq: [
        {
            q: qsTr("How does Swap Mode work?"),
            a: qsTr("Your webcam feed is streamed to our AI model, which transforms you into a chosen character in real time. The swapped video plays on the Stage, and you can send it to OBS, a virtual camera, or popout windows.")
        },
        {
            q: qsTr("Can I change the swap engine or remove the watermark?"),
            a: qsTr("Standard is watermark-free at %1 credits/sec. HD adds smooth 30fps at %2 credits/sec (the HD multiplier). Switch engines between swaps from the stage controls.").arg(Backend.creditsPerSecond.toFixed(0)).arg((Backend.creditsPerSecond * Math.max(1, Backend.hdMultiplier)).toFixed(0))
        },
        {
            q: qsTr("What are credits and how do they work?"),
            a: qsTr("Credits are the currency for live swaps. %1 credits = 1 second of swapped video at Standard rate. The meter only runs while swapped frames are actually on screen — warmup and idle cost nothing.").arg(Backend.creditsPerSecond.toFixed(0))
        },
        {
            q: qsTr("How do I capture LiveMorph in OBS?"),
            a: qsTr("Start the OBS stream from the action bar, then add a Browser Source in OBS pointing at the MJPEG stream URL shown in the status bar. You can also drag the popout window straight into an OBS scene, or capture the Preview window (1280×720, OBS-capturable) — use Clean Mode (Ctrl+Shift+C) to hide its chrome.")
        },
        {
            q: qsTr("The preview is black / I see nothing"),
            a: qsTr("A black Stage usually means the camera feed hasn't reached the engine yet. Check that no other app is using the camera, that the connection pill shows connected, and give the first frame up to 35 seconds to arrive.")
        },
        {
            q: qsTr("Sign-in keeps failing"),
            a: qsTr("Check your spam folder and make sure the email address is correct. Codes expire after a few minutes. If you still can't sign in, request a new code — the previous link keeps working until it expires.")
        },
        {
            q: qsTr("I paid but credits did not arrive"),
            a: qsTr("Reopen the app and wait about 30 seconds — crypto settlements can take a few minutes to confirm on the network. If credits still haven't landed, contact support with your payment reference and we'll resolve it manually.")
        },
        {
            q: qsTr("The stream disconnects mid-session"),
            a: qsTr("You pay for frames, not time. If the connection drops before frames reached your screen, the warmup period is free; if you were mid-swap the meter stops the moment frames stop. Reconnect and the session resumes fresh.")
        },
        {
            q: qsTr("Can I get a refund?"),
            a: qsTr("Credits are non-refundable once delivered, but we review billing issues case by case. If a payment failed but you were charged, or a technical fault burned credits, contact support with your order reference and we'll make it right.")
        },
        {
            q: qsTr("Where is my data stored? Is it private?"),
            a: qsTr("Camera frames are processed in real time to produce the swap and are not stored. Your reference images are kept only as reusable characters you control — delete them from your library anytime.")
        },
        {
            q: qsTr("How do I contact support?"),
            a: qsTr("Use the Contact support link in this drawer's footer. For bugs, tap Report a bug - it copies a diagnostics summary that you can paste straight into the support page.")
        },
        {
            q: qsTr("How do I record my swap?"),
            a: qsTr("Press F12 (or the REC button in the action bar) to start/stop recording the morphed output. Files save to your chosen recordings folder (Settings > Recording) as .mp4, with crash recovery that re-offers orphaned .part files on next launch.")
        },
        {
            q: qsTr("How do I use the virtual camera?"),
            a: qsTr("Settings > Stream > Start Virtual Camera exposes the swapped video as a system camera (v4l2loopback on Linux, OBS Virtual Camera on Windows). Pick it as the camera in Zoom, Meet, Discord, etc.")
        },
        {
            q: qsTr("How do I add my own character?"),
            a: qsTr("In the workshop, drop an image into an empty slot (or use Customize > Save as character). Accept the upload consent once; the image is stored as a reusable character you can rename, delete, or hide.")
        },
        {
            q: qsTr("What are presets and prompts?"),
            a: qsTr("Presets are saved prompt styles. The prompt bar under the stage commits your text prompt to the engine; scene mode adds a background scene on top of the character. The Customize panel has style/scene chips and a reference-image dropzone.")
        },
        {
            q: qsTr("Keyboard shortcuts?"),
            a: qsTr("Space = start/stop swap, F12 = record, Ctrl+P = preview window, Ctrl+Shift+P = popout window, ? = this shortcuts sheet, Esc = close topmost overlay. In the preview window: Ctrl+Shift+C toggles clean mode, F11 fullscreen.")
        },
        {
            q: qsTr("What is the camera PiP?"),
            a: qsTr("The draggable picture-in-picture shows your local camera over the stage. Drag it to any corner to dock. Settings > General > Input camera PiP controls when it shows (always / only while swapping / never). It is forced visible until your first successful swap.")
        },
        {
            q: qsTr("Standard vs HD engine?"),
            a: qsTr("Standard is the default engine. HD (smooth 30fps) is available on paid tiers and can be picked from the stage controls (ENGINE segment). HD burns credits at the HD multiplier shown in the rate pill.")
        },
        {
            q: qsTr("Why did my session stop or cool down?"),
            a: qsTr("Sessions stop when credits run out, the connection fails, or no video frame arrives within 35s. After a failed swap there is a short cooldown (shown on the button) before you can start again.")
        },
        {
            q: qsTr("Where are my downloads and recordings?"),
            a: qsTr("The Downloads icon in the top bar lists tutorial videos and downloads from the platform. Recordings live in your recordings folder (Settings > Recording) and appear in the notification center when saved.")
        },
        {
            q: qsTr("How do I change language or appearance?"),
            a: qsTr("Settings > General > Language switches the interface language (translated live, cached locally). Compact chrome collapses the bars on small windows automatically.")
        },
        {
            q: qsTr("How do I update or check the version?"),
            a: qsTr("Settings > About shows the current version and has a Check for updates button. The app also notifies you when a new version is available.")
        }
    ]

    // Scrim — Electron bg-black/60
    Rectangle {
        anchors.fill: parent
        color: Colors.overlayScrim
        opacity: root.open ? 1 : 0
        MouseArea {
            anchors.fill: parent
            onClicked: root.open = false
        }
    }

    // Drawer panel (Electron w-[480px])
    Rectangle {
        id: panel
        width: Math.min(Theme.helpDrawerWidth, root.width * 0.92)
        height: parent.height
        x: open ? root.width - width : root.width
        y: 0
        color: Colors.surfaceOverlay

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

        ColumnLayout {
            anchors.fill: parent
            spacing: 0

            // Header (Electron: "Help" + X) — honeycomb only in this hero band
            Rectangle {
                Layout.fillWidth: true
                height: Theme.drawerHeaderHeight
                color: Colors.surfaceRaised
                clip: true

                Honeycomb {
                    anchors.fill: parent
                    cellSize: Theme.honeycombCell
                    lineColor: Colors.honeycombLineFaint
                    opacity: 0.4
                    focusX: width * 0.15
                    focusY: height * 0.5
                    fadeRadius: width * 0.45
                }
                Rectangle {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    height: 1
                    color: Colors.surfaceBorder
                    z: Theme.zLocal1
                }
                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: Theme.spacingLg
                    anchors.rightMargin: Theme.spacingSm
                    spacing: Theme.gapCard
                    HexBadge {
                        size: 30
                        iconName: "help-circle"
                        iconSize: 15
                        lineWidth: 1
                        lineColor: Colors.accent30
                        fillColor: Colors.accent12
                        iconColor: Colors.accentHover
                    }
                    Text {
                        text: qsTr("Help")
                        color: Colors.textPrimary
                        font.family: Theme.fontHeading.family
                        font.pixelSize: Theme.fontHeading.pixelSize
                        font.weight: Font.Bold
                        Layout.fillWidth: true
                    }
                    IconButton {
                        id: headerClose
                        name: "x"
                        iconSize: 14
                        emphasis: true
                        accessibleName: qsTr("Close help")
                        Layout.alignment: Qt.AlignVCenter
                        onClicked: root.open = false
                    }
                }
            }

            // FAQ accordion
            Flickable {
                Layout.fillWidth: true
                Layout.fillHeight: true
                contentHeight: faqCol.implicitHeight + Theme.spacingXl
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: StyledScrollBar { thin: true }

                Column {
                    id: faqCol
                    width: parent.width
                    spacing: 0

                    Repeater {
                        model: root.faq.length
                        delegate: Column {
                            id: faqItem
                            required property int index
                            readonly property var item: root.faq[index]
                            readonly property bool expanded: root.expandedIndex === faqItem.index
                            width: faqCol.width
                            spacing: 0

                            // Question card — a real Button so it is
                            // keyboard-focusable/activatable (Space/Enter)
                            // and announced with its expanded state; height
                            // follows the wrapped label.
                            Button {
                                id: qBtn
                                width: parent.width - 24
                                x: 12
                                implicitHeight: qRow.implicitHeight + 20
                                hoverEnabled: true
                                Accessible.role: Accessible.Button
                                Accessible.name: faqItem.item.q
                                Accessible.description: faqItem.expanded
                                    ? qsTr("Expanded. Activate to collapse.")
                                    : qsTr("Collapsed. Activate to expand.")
                                onClicked: root.expandedIndex = faqItem.expanded ? -1 : faqItem.index
                                background: Rectangle {
                                    radius: Theme.radiusMd
                                    color: faqItem.expanded ? Colors.accent06
                                         : qBtn.hovered ? Colors.surfaceHover
                                         : Colors.surfaceRaised
                                    border.width: 1
                                    border.color: faqItem.expanded ? Colors.accent30
                                                 : qBtn.hovered ? Colors.surfaceBorderStrong
                                                 : Colors.surfaceBorderSubtle
                                    FocusRing { shown: qBtn.activeFocus; ringRadius: Theme.radiusMd }
                                }
                                contentItem: RowLayout {
                                    id: qRow
                                    anchors.fill: parent
                                    anchors.leftMargin: Theme.spacingMd
                                    anchors.rightMargin: Theme.gapCard
                                    spacing: Theme.spacingSm
                                    Icon {
                                        name: "message-circle"
                                        size: Theme.iconSm
                                        color: faqItem.expanded ? Colors.accentHover : Colors.textMuted
                                    }
                                    Text {
                                        text: faqItem.item.q
                                        color: faqItem.expanded ? Colors.textPrimary : Colors.textSecondary
                                        font.family: Theme.fontUi.family
                                        font.pixelSize: Theme.fontSmall.pixelSize
                                        font.weight: faqItem.expanded ? Font.Bold : Font.Normal
                                        Layout.fillWidth: true
                                        wrapMode: Text.WordWrap
                                        lineHeight: 1.3
                                    }
                                    // Expand indicator inside a hex outline
                                    // (plus when collapsed, chevron when open)
                                    Item {
                                        Layout.preferredWidth: 24
                                        Layout.preferredHeight: 24
                                        Hexagon {
                                            anchors.centerIn: parent
                                            size: 22
                                            lineWidth: faqItem.expanded ? 1 : 0
                                            lineColor: Colors.accent30
                                            fillColor: faqItem.expanded ? Colors.accent12 : Colors.transparent
                                        }
                                        Icon {
                                            anchors.centerIn: parent
                                            name: faqItem.expanded ? "chevron-down" : "plus"
                                            size: 12
                                            color: faqItem.expanded ? Colors.accentHover : Colors.textMuted
                                            rotation: faqItem.expanded ? 180 : 0
                                        }
                                    }
                                }
                            }

                            Item { width: 1; height: faqItem.expanded ? 6 : 0 }

                            // Answer (inset panel under the expanded question)
                            Rectangle {
                                visible: faqItem.expanded
                                width: parent.width - 24
                                x: 12
                                implicitHeight: ansTxt.implicitHeight + 24
                                radius: Theme.radiusMd
                                color: Colors.surfaceBase
                                border.color: Colors.surfaceBorderSubtle
                                border.width: 1
                                Text {
                                    id: ansTxt
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.top: parent.top
                                    anchors.margins: Theme.spacingMd
                                    text: faqItem.item.a
                                    color: Colors.textSecondary
                                    font.family: Theme.fontUi.family
                                    font.pixelSize: Theme.fontSmall.pixelSize
                                    wrapMode: Text.WordWrap
                                    lineHeight: 1.5
                                }
                            }

                            Item { width: 1; height: 8 }
                        }
                    }
                }
            }

            // Footer: four shared action buttons (support / bug / report
            // content / AUP) — keyboard-focusable, 40px touch targets, named.
            Rectangle {
                Layout.fillWidth: true
                implicitHeight: footFlow.implicitHeight + 24
                color: Colors.surfaceRaised
                Rectangle {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    height: 1
                    color: Colors.surfaceBorder
                }
                Flow {
                    id: footFlow
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.margins: Theme.spacingMd
                    spacing: Theme.spacingSm

                    GhostButton {
                        height: 40
                        text: qsTr("Contact support")
                        iconName: "mail"
                        onClicked: Backend.openExternal(Constants.urlSupport)
                    }
                    GhostButton {
                        height: 40
                        text: root.bugReportFlash.length ? qsTr("Copied!") : qsTr("Report a bug")
                        iconName: root.bugReportFlash.length ? "check" : "copy"
                        onClicked: {
                            Backend.copyToClipboard(
                                qsTr("LiveMorph v%1 · %2 · device %3")
                                    .arg(App.appVersion || Backend.appVersion)
                                    .arg(Qt.platform.os)
                                    .arg(Backend.deviceId))
                            root.bugReportFlash = qsTr("Copied!")
                            flashTimer.restart()
                        }
                    }
                    // Destructive-semantics link keeps the error tint via the
                    // shared destructive secondary button.
                    SecondaryButton {
                        compact: true
                        destructive: true
                        height: 40
                        text: qsTr("Report content")
                        iconName: "shield-alert"
                        onClicked: Backend.openExternal(Constants.urlReport)
                    }
                    // Same LiveMorph AUP URL as Settings ▸ About and the
                    // upload-consent dialog, so every entry point lands on one
                    // policy.
                    GhostButton {
                        height: 40
                        text: qsTr("Read AUP")
                        iconName: "file-text"
                        onClicked: Backend.openExternal(Constants.urlAup)
                    }
                }
            }
        }
    }

    Timer {
        id: flashTimer
        interval: 4000
        onTriggered: root.bugReportFlash = ""
    }
}
