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
    Accessible.name: qsTr("HELP")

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
            q: qsTr("HOW DOES SWAP MODE WORK?"),
            a: qsTr("YOUR WEBCAM FEED IS STREAMED TO OUR AI MODEL, WHICH TRANSFORMS YOU INTO A CHOSEN CHARACTER IN REAL TIME. THE SWAPPED VIDEO PLAYS ON THE STAGE, AND YOU CAN SEND IT TO OBS, A VIRTUAL CAMERA, OR POPOUT WINDOWS.")
        },
        {
            q: qsTr("CAN I CHANGE THE SWAP ENGINE OR REMOVE THE WATERMARK?"),
            a: qsTr("STANDARD IS WATERMARK-FREE AT %1 CREDITS/SEC. HD ADDS SMOOTH 30FPS AT %2 CREDITS/SEC (THE HD MULTIPLIER). SWITCH ENGINES BETWEEN SWAPS FROM THE STAGE CONTROLS.").arg(Backend.creditsPerSecond.toFixed(0)).arg((Backend.creditsPerSecond * Math.max(1, Backend.hdMultiplier)).toFixed(0))
        },
        {
            q: qsTr("WHAT ARE CREDITS AND HOW DO THEY WORK?"),
            a: qsTr("CREDITS ARE THE CURRENCY FOR LIVE SWAPS. %1 CREDITS = 1 SECOND OF SWAPPED VIDEO AT STANDARD RATE. THE METER ONLY RUNS WHILE SWAPPED FRAMES ARE ACTUALLY ON SCREEN — WARMUP AND IDLE COST NOTHING.").arg(Backend.creditsPerSecond.toFixed(0))
        },
        {
            q: qsTr("HOW DO I CAPTURE LIVEMORPH IN OBS?"),
            a: qsTr("START THE OBS STREAM FROM THE ACTION BAR, THEN ADD A BROWSER SOURCE IN OBS POINTING AT THE MJPEG STREAM URL SHOWN IN THE STATUS BAR. YOU CAN ALSO DRAG THE POPOUT WINDOW STRAIGHT INTO AN OBS SCENE, OR CAPTURE THE PREVIEW WINDOW (1280×720, OBS-CAPTURABLE) — USE CLEAN MODE (CTRL+SHIFT+C) TO HIDE ITS CHROME.")
        },
        {
            q: qsTr("THE PREVIEW IS BLACK / I SEE NOTHING"),
            a: qsTr("A BLACK STAGE USUALLY MEANS THE CAMERA FEED HASN'T REACHED THE ENGINE YET. CHECK THAT NO OTHER APP IS USING THE CAMERA, THAT THE CONNECTION PILL SHOWS CONNECTED, AND GIVE THE FIRST FRAME UP TO 35 SECONDS TO ARRIVE.")
        },
        {
            q: qsTr("SIGN-IN KEEPS FAILING"),
            a: qsTr("CHECK YOUR SPAM FOLDER AND MAKE SURE THE EMAIL ADDRESS IS CORRECT. CODES EXPIRE AFTER A FEW MINUTES. IF YOU STILL CAN'T SIGN IN, REQUEST A NEW CODE — THE PREVIOUS LINK KEEPS WORKING UNTIL IT EXPIRES.")
        },
        {
            q: qsTr("I PAID BUT CREDITS DID NOT ARRIVE"),
            a: qsTr("REOPEN THE APP AND WAIT ABOUT 30 SECONDS — CRYPTO SETTLEMENTS CAN TAKE A FEW MINUTES TO CONFIRM ON THE NETWORK. IF CREDITS STILL HAVEN'T LANDED, CONTACT SUPPORT WITH YOUR PAYMENT REFERENCE AND WE'LL RESOLVE IT MANUALLY.")
        },
        {
            q: qsTr("THE STREAM DISCONNECTS MID-SESSION"),
            a: qsTr("YOU PAY FOR FRAMES, NOT TIME. IF THE CONNECTION DROPS BEFORE FRAMES REACHED YOUR SCREEN, THE WARMUP PERIOD IS FREE; IF YOU WERE MID-SWAP THE METER STOPS THE MOMENT FRAMES STOP. RECONNECT AND THE SESSION RESUMES FRESH.")
        },
        {
            q: qsTr("CAN I GET A REFUND?"),
            a: qsTr("CREDITS ARE NON-REFUNDABLE ONCE DELIVERED, BUT WE REVIEW BILLING ISSUES CASE BY CASE. IF A PAYMENT FAILED BUT YOU WERE CHARGED, OR A TECHNICAL FAULT BURNED CREDITS, CONTACT SUPPORT WITH YOUR ORDER REFERENCE AND WE'LL MAKE IT RIGHT.")
        },
        {
            q: qsTr("WHERE IS MY DATA STORED? IS IT PRIVATE?"),
            a: qsTr("CAMERA FRAMES ARE PROCESSED IN REAL TIME TO PRODUCE THE SWAP AND ARE NOT STORED. YOUR REFERENCE IMAGES ARE KEPT ONLY AS REUSABLE CHARACTERS YOU CONTROL — DELETE THEM FROM YOUR LIBRARY ANYTIME.")
        },
        {
            q: qsTr("HOW DO I CONTACT SUPPORT?"),
            a: qsTr("USE THE CONTACT SUPPORT LINK IN THIS DRAWER'S FOOTER. FOR BUGS, TAP REPORT A BUG - IT COPIES A DIAGNOSTICS SUMMARY THAT YOU CAN PASTE STRAIGHT INTO THE SUPPORT PAGE.")
        },
        {
            q: qsTr("HOW DO I RECORD MY SWAP?"),
            a: qsTr("PRESS F12 (OR THE REC BUTTON IN THE ACTION BAR) TO START/STOP RECORDING THE MORPHED OUTPUT. FILES SAVE TO YOUR CHOSEN RECORDINGS FOLDER (SETTINGS > RECORDING) AS .MP4, WITH CRASH RECOVERY THAT RE-OFFERS ORPHANED .PART FILES ON NEXT LAUNCH.")
        },
        {
            q: qsTr("HOW DO I USE THE VIRTUAL CAMERA?"),
            a: qsTr("SETTINGS > STREAM > START VIRTUAL CAMERA EXPOSES THE SWAPPED VIDEO AS A SYSTEM CAMERA (V4L2LOOPBACK ON LINUX, OBS VIRTUAL CAMERA ON WINDOWS). PICK IT AS THE CAMERA IN ZOOM, MEET, DISCORD, ETC.")
        },
        {
            q: qsTr("HOW DO I ADD MY OWN CHARACTER?"),
            a: qsTr("IN THE WORKSHOP, DROP AN IMAGE INTO AN EMPTY SLOT (OR USE CUSTOMIZE > SAVE AS CHARACTER). ACCEPT THE UPLOAD CONSENT ONCE; THE IMAGE IS STORED AS A REUSABLE CHARACTER YOU CAN RENAME, DELETE, OR HIDE.")
        },
        {
            q: qsTr("WHAT ARE PRESETS AND PROMPTS?"),
            a: qsTr("PRESETS ARE SAVED PROMPT STYLES. THE PROMPT BAR UNDER THE STAGE COMMITS YOUR TEXT PROMPT TO THE ENGINE; SCENE MODE ADDS A BACKGROUND SCENE ON TOP OF THE CHARACTER. THE CUSTOMIZE PANEL HAS STYLE/SCENE CHIPS AND A REFERENCE-IMAGE DROPZONE.")
        },
        {
            q: qsTr("KEYBOARD SHORTCUTS?"),
            a: qsTr("SPACE = START/STOP SWAP, F12 = RECORD, CTRL+P = PREVIEW WINDOW, CTRL+SHIFT+P = POPOUT WINDOW, ? = THIS SHORTCUTS SHEET, ESC = CLOSE TOPMOST OVERLAY. IN THE PREVIEW WINDOW: CTRL+SHIFT+C TOGGLES CLEAN MODE, F11 FULLSCREEN.")
        },
        {
            q: qsTr("WHAT IS THE CAMERA PIP?"),
            a: qsTr("THE DRAGGABLE PICTURE-IN-PICTURE SHOWS YOUR LOCAL CAMERA OVER THE STAGE. DRAG IT TO ANY CORNER TO DOCK. SETTINGS > GENERAL > INPUT CAMERA PIP CONTROLS WHEN IT SHOWS (ALWAYS / ONLY WHILE SWAPPING / NEVER). IT IS FORCED VISIBLE UNTIL YOUR FIRST SUCCESSFUL SWAP.")
        },
        {
            q: qsTr("STANDARD VS HD ENGINE?"),
            a: qsTr("STANDARD IS THE DEFAULT ENGINE. HD (SMOOTH 30FPS) UNLOCKS WITH AN ELIGIBLE CREDIT PACK AND CAN BE PICKED FROM THE STAGE CONTROLS (ENGINE SEGMENT). HD BURNS CREDITS AT THE HD MULTIPLIER SHOWN IN THE RATE PILL.")
        },
        {
            q: qsTr("WHY DID MY SESSION STOP OR COOL DOWN?"),
            a: qsTr("SESSIONS STOP WHEN CREDITS RUN OUT, THE CONNECTION FAILS, OR NO VIDEO FRAME ARRIVES WITHIN 35S. AFTER A FAILED SWAP THERE IS A SHORT COOLDOWN (SHOWN ON THE BUTTON) BEFORE YOU CAN START AGAIN.")
        },
        {
            q: qsTr("WHERE ARE MY DOWNLOADS AND RECORDINGS?"),
            a: qsTr("THE DOWNLOADS ICON IN THE TOP BAR LISTS TUTORIAL VIDEOS AND DOWNLOADS FROM THE PLATFORM. RECORDINGS LIVE IN YOUR RECORDINGS FOLDER (SETTINGS > RECORDING) AND APPEAR IN THE NOTIFICATION CENTER WHEN SAVED.")
        },
        {
            q: qsTr("HOW DO I CHANGE LANGUAGE OR APPEARANCE?"),
            a: qsTr("SETTINGS > GENERAL > LANGUAGE SWITCHES THE INTERFACE LANGUAGE (TRANSLATED LIVE, CACHED LOCALLY). COMPACT CHROME COLLAPSES THE BARS ON SMALL WINDOWS AUTOMATICALLY.")
        },
        {
            q: qsTr("HOW DO I UPDATE OR CHECK THE VERSION?"),
            a: qsTr("SETTINGS > ABOUT SHOWS THE CURRENT VERSION AND HAS A CHECK FOR UPDATES BUTTON. THE APP ALSO NOTIFIES YOU WHEN A NEW VERSION IS AVAILABLE.")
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
                        text: qsTr("HELP")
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
                        accessibleName: qsTr("CLOSE HELP")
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
                                    ? qsTr("EXPANDED. ACTIVATE TO COLLAPSE.")
                                    : qsTr("COLLAPSED. ACTIVATE TO EXPAND.")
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
                        text: qsTr("CONTACT SUPPORT")
                        iconName: "mail"
                        onClicked: Backend.openExternal(Constants.urlSupport)
                    }
                    GhostButton {
                        height: 40
                        text: root.bugReportFlash.length ? qsTr("COPIED!") : qsTr("REPORT A BUG")
                        iconName: root.bugReportFlash.length ? "check" : "copy"
                        onClicked: {
                            Backend.copyToClipboard(
                                qsTr("LIVEMORPH V%1 · %2 · DEVICE %3")
                                    .arg(App.appVersion || Backend.appVersion)
                                    .arg(Qt.platform.os)
                                    .arg(Backend.deviceId))
                            root.bugReportFlash = qsTr("COPIED!")
                            flashTimer.restart()
                        }
                    }
                    // Destructive-semantics link keeps the error tint via the
                    // shared destructive secondary button.
                    SecondaryButton {
                        compact: true
                        destructive: true
                        height: 40
                        text: qsTr("REPORT CONTENT")
                        iconName: "shield-alert"
                        onClicked: Backend.openExternal(Constants.urlReport)
                    }
                    // Same LiveMorph AUP URL as Settings ▸ About and the
                    // upload-consent dialog, so every entry point lands on one
                    // policy.
                    GhostButton {
                        height: 40
                        text: qsTr("READ AUP")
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
