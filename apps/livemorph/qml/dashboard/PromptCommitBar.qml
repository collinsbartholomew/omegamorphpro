import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import LiveMorph

/**
 * Stage prompt bars (Electron l1/Fu, ground truth):
 *   ONE full-bleed row under the stage: border-t, px-4 py-1.5, inner
 *   max-w-[880px] centered: prompt bar + background bar side-by-side,
 *   EQUAL flex-1 halves, each rounded-md bordered form: leading icon ·
 *   controlled input (value = committed; Escape reverts) · trailing 24px
 *   send button — idle bg-surface-overlay NO border · dirty bg-accent
 *   white · applied bg-success/15 + check (1.5s).
 */
Rectangle {
    id: root
    color: Colors.surfaceBase
    implicitHeight: Theme.promptBarHeight

    // Compact width: below this the per-bar chrome (leading icon tile and
    // character counter) collapses so each input keeps a usable field; the
    // send button stays a full keyboard target either way.
    readonly property bool compact: width < 760

    Rectangle {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        height: 1
        color: Colors.surfaceBorder
    }

    // Controlled drafts (Electron: input value == committed when not editing)
    property string promptDraft: ""
    property string sceneDraft: ""

    Component.onCompleted: {
        promptDraft = Session.activePrompt
        sceneDraft = Session.scenePrompt || ""
    }

    Connections {
        target: Session
        function onActivePromptChanged() {
            if (!promptField.activeFocus)
                root.promptDraft = Session.activePrompt
        }
        function onScenePromptChanged() {
            if (!sceneField.activeFocus)
                root.sceneDraft = Session.scenePrompt || ""
        }
    }

    RowLayout {
        anchors.fill: parent
        // Electron: inner max-w-[880px] centered cluster
        anchors.leftMargin: Math.max(root.compact ? 8 : 16, (parent.width - Constants.maxPromptBarWidth) / 2)
        anchors.rightMargin: Math.max(root.compact ? 8 : 16, (parent.width - Constants.maxPromptBarWidth) / 2)
        anchors.topMargin: 6
        anchors.bottomMargin: 6
        spacing: Theme.spacingSm

        Item { Layout.fillWidth: true; Layout.maximumWidth: 40 }

        // ── Prompt bar ────────────────────────────────────────────
        Rectangle {
            id: promptBarCard
            Layout.fillWidth: true
            height: 36
            radius: Theme.radiusMd
            color: Colors.surfaceRaised
            border.color: promptField.activeFocus ? Colors.accent40
                        : promptBarMa.containsMouse ? Colors.surfaceBorderStrong
                        : Colors.surfaceBorder
            border.width: 1

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 6
                anchors.rightMargin: Theme.spacingXs
                spacing: 6

                Item {
                    width: 24; height: 24
                    visible: !root.compact
                    Layout.leftMargin: 2
                    Hexagon {
                        anchors.centerIn: parent
                        size: 25
                        lineWidth: 1
                        lineColor: Colors.surfaceBorderSubtle
                        fillColor: Colors.surfaceOverlay
                    }
                    Icon {
                        anchors.centerIn: parent
                        name: "wand-sparkles"
                        size: 13
                        color: promptField.activeFocus ? Colors.accentHover : Colors.textMuted
                    }
                }

                TextField {
                    id: promptField
                    Accessible.name: qsTr("CHARACTER TRANSFORMATION PROMPT")
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    background: null
                    leftPadding: 0
                    rightPadding: 0
                    // Hard cap: an oversized prompt becomes one huge WS frame
                    // and can kill the session (proxy frame limit).
                    maximumLength: Constants.maxPromptLength
                    text: root.promptDraft
                    placeholderText: qsTr("ADD SUNGLASSES, A HAT, OR A NEW BACKGROUND…")
                    color: Colors.textPrimary
                    placeholderTextColor: Colors.textMuted
                    font.pixelSize: Theme.fontMono.pixelSize
                    selectByMouse: true
                    selectionColor: Colors.selectionBg
                    selectedTextColor: Colors.selectionText
                    onTextEdited: root.promptDraft = text
                    // Escape reverts to the committed value (Electron). The
                    // window-level Shortcut owns Escape, so delegate via
                    // escapeReverts (main.qml routes it here); the Keys handler
                    // stays as a fallback for non-window contexts.
                    escapeReverts: true
                    onEscapeRevertRequested: {
                        root.promptDraft = Session.activePrompt
                        focus = false
                    }
                    Keys.onEscapePressed: {
                        root.promptDraft = Session.activePrompt
                        focus = false
                    }
                    Keys.onReturnPressed: commitPrompt()
                    onActiveFocusChanged: {
                        // Commit on blur so a typed prompt is never silently lost.
                        if (!activeFocus)
                            commitPrompt()
                    }
                }

                // Character counter (warns at the cap). Fixed width so the
                // digit-count change never resizes the field mid-typing;
                // hidden at compact width where the field needs the room.
                Text {
                    visible: !root.compact
                    Layout.preferredWidth: 46
                    horizontalAlignment: Text.AlignRight
                    text: promptField.text.length + "/" + promptField.maximumLength
                    color: promptField.text.length >= promptField.maximumLength
                           ? Colors.statusWarning : Colors.textMuted
                    font.pixelSize: Theme.fontMicro.pixelSize
                    font.family: Theme.fontMono.family
                    Layout.alignment: Qt.AlignVCenter
                }

                // 26px send hexagon: idle → dirty solid white → applied green.
                // Full keyboard target (Tab + Return/Space) with a focus ring.
                Item {
                    id: promptSend
                    property bool dirty: root.promptDraft.trim() !== Session.activePrompt
                    width: 26; height: 26
                    activeFocusOnTab: true
                    Accessible.role: Accessible.Button
                    Accessible.name: qsTr("SEND PROMPT")
                    Accessible.focusable: true
                    Keys.onReturnPressed: promptSendMa.clicked(null)
                    Keys.onSpacePressed: promptSendMa.clicked(null)
                    FocusRing { shown: promptSend.activeFocus; ringRadius: Theme.radiusFull }
                    Hexagon {
                        anchors.centerIn: parent
                        size: 28
                        lineWidth: (promptApplied.running || promptSend.dirty) ? 1 : 0
                        lineColor: promptApplied.running ? Colors.statusSuccess : Colors.accent
                        fillColor: promptApplied.running ? Colors.statusSuccess15
                                 : promptSend.dirty ? Colors.accent
                                 : Colors.surfaceOverlay
                    }

                    Icon {
                        anchors.centerIn: parent
                        name: promptApplied.running ? "check" : "send"
                        size: 12
                        emphasis: promptApplied.running
                        color: promptApplied.running ? Colors.statusSuccess
                             : promptSend.dirty ? Colors.textOnAccent
                             : Colors.textMuted
                    }

                    Timer { id: promptApplied; interval: 1500 }

                    MouseArea {
                        id: promptSendMa
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: commitPrompt()
                    }
                }
            }

            MouseArea {
                id: promptBarMa
                anchors.fill: parent
                hoverEnabled: true
                acceptedButtons: Qt.NoButton
            }
        }

        // ── Background bar (equal half) ────────────────────────────
        Rectangle {
            id: bgBarCard
            Layout.fillWidth: true
            height: 36
            radius: Theme.radiusMd
            color: Colors.surfaceRaised
            border.color: sceneField.activeFocus ? Colors.accent40
                        : bgBarMa.containsMouse ? Colors.surfaceBorderStrong
                        : Colors.surfaceBorder
            border.width: 1

            RowLayout {
                anchors.fill: parent
                anchors.leftMargin: 6
                anchors.rightMargin: Theme.spacingXs
                spacing: 6

                Item {
                    width: 24; height: 24
                    visible: !root.compact
                    Layout.leftMargin: 2
                    Hexagon {
                        anchors.centerIn: parent
                        size: 25
                        lineWidth: 1
                        lineColor: Colors.surfaceBorderSubtle
                        fillColor: Colors.surfaceOverlay
                    }
                    Icon {
                        anchors.centerIn: parent
                        name: "image"
                        size: 13
                        color: sceneField.activeFocus ? Colors.accentHover : Colors.textMuted
                    }
                }

                TextField {
                    id: sceneField
                    Accessible.name: qsTr("BACKGROUND SCENE")
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    background: null
                    leftPadding: 0
                    rightPadding: 0
                    // Scene text is composed into the SAME WS prompt frame as
                    // the main prompt, so it gets the same hard cap (an
                    // oversized scene would kill the session at the proxy's
                    // frame limit).
                    maximumLength: Constants.maxPromptLength
                    text: root.sceneDraft
                    placeholderText: qsTr("SET THE BACKGROUND… E.G. A SUNLIT BEACH")
                    color: Colors.textPrimary
                    placeholderTextColor: Colors.textMuted
                    font.pixelSize: Theme.fontMono.pixelSize
                    selectByMouse: true
                    selectionColor: Colors.selectionBg
                    selectedTextColor: Colors.selectionText
                    onTextEdited: root.sceneDraft = text
                    escapeReverts: true
                    onEscapeRevertRequested: {
                        root.sceneDraft = Session.scenePrompt || ""
                        focus = false
                    }
                    Keys.onEscapePressed: {
                        root.sceneDraft = Session.scenePrompt || ""
                        focus = false
                    }
                    Keys.onReturnPressed: {
                        Session.setScenePrompt(text.trim())
                        sceneApplied.restart()
                    }
                    // Commit on blur too (Return above also fires editingFinished;
                    // setScenePrompt is idempotent so a double commit is harmless).
                    onEditingFinished: {
                        if (root.sceneDraft.trim() !== (Session.scenePrompt || "")) {
                            Session.setScenePrompt(root.sceneDraft.trim())
                            sceneApplied.restart()
                        }
                    }
                }

                // Character counter (warns at the cap), mirroring the prompt
                // bar: fixed width, hidden at compact width.
                Text {
                    visible: !root.compact
                    Layout.preferredWidth: 46
                    horizontalAlignment: Text.AlignRight
                    text: sceneField.text.length + "/" + sceneField.maximumLength
                    color: sceneField.text.length >= sceneField.maximumLength
                           ? Colors.statusWarning : Colors.textMuted
                    font.pixelSize: Theme.fontMicro.pixelSize
                    font.family: Theme.fontMono.family
                    Layout.alignment: Qt.AlignVCenter
                }

                Item {
                    id: sceneSend
                    property bool dirty: root.sceneDraft.trim() !== (Session.scenePrompt || "")
                    width: 26; height: 26
                    activeFocusOnTab: true
                    Accessible.role: Accessible.Button
                    Accessible.name: qsTr("SEND BACKGROUND")
                    Accessible.focusable: true
                    Keys.onReturnPressed: sceneSendMa.clicked(null)
                    Keys.onSpacePressed: sceneSendMa.clicked(null)
                    FocusRing { shown: sceneSend.activeFocus; ringRadius: Theme.radiusFull }
                    Hexagon {
                        anchors.centerIn: parent
                        size: 28
                        lineWidth: (sceneApplied.running || sceneSend.dirty) ? 1 : 0
                        lineColor: sceneApplied.running ? Colors.statusSuccess : Colors.accent
                        fillColor: sceneApplied.running ? Colors.statusSuccess15
                                 : sceneSend.dirty ? Colors.accent
                                 : Colors.surfaceOverlay
                    }

                    Icon {
                        anchors.centerIn: parent
                        name: sceneApplied.running ? "check" : "send"
                        size: 12
                        emphasis: sceneApplied.running
                        color: sceneApplied.running ? Colors.statusSuccess
                             : sceneSend.dirty ? Colors.textOnAccent
                             : Colors.textMuted
                    }

                    Timer { id: sceneApplied; interval: 1500 }

                    MouseArea {
                        id: sceneSendMa
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            if (root.sceneDraft.trim() !== (Session.scenePrompt || "")) {
                                Session.setScenePrompt(root.sceneDraft.trim())
                                sceneApplied.restart()
                            }
                        }
                    }
                }
            }

            MouseArea {
                id: bgBarMa
                anchors.fill: parent
                hoverEnabled: true
                acceptedButtons: Qt.NoButton
            }
        }

        Item { Layout.fillWidth: true; Layout.maximumWidth: 40 }
    }

    // Coalesces typing bursts / rapid Enter into ONE engine round-trip.
    Timer {
        id: commitDebounce
        interval: 400
        onTriggered: {
            const p = root.promptDraft.trim()
            if (p !== Session.activePrompt) {
                Session.commitPrompt(p)
                promptApplied.restart()
            }
        }
    }

    function commitPrompt() {
        const p = promptDraft.trim()
        if (p === Session.activePrompt) return
        commitDebounce.restart()
    }
}
