pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Controls as Controls
import QtQuick.Dialogs
import QtQuick.Layouts

ColumnLayout {
    id: root

    objectName: "realtimePromptComposer"

    property string draft: ""
    property bool disabled: false
    property bool compact: root.width < Metrics.contentWidthNarrow + Metrics.spacing3xl
    readonly property int actionHeight: root.compact || Platform.mobile ? Metrics.minimumTouchTarget : Metrics.controlHeightSm
    property bool allowToggleEnhance: true
    property bool showImageReference: true
    property bool showFastHd: true
    property int maxReferenceDimension: 1024
    property int maximumPromptCharacters: 3500
    property url pendingReference: ""
    property url referencePreviewUrl: ""
    property string referenceName: qsTr("Reference image")
    property bool referenceLoading: false
    property string placeholderText: qsTr("Describe how you want to edit the video…")
    readonly property bool hasReference: String(Session.referenceImage).length > 0
    readonly property bool canSubmit: !root.disabled && !root.referenceLoading && (root.draft.trim().length > 0 || root.hasReference)
    readonly property string activeCharacterId: Session.characterId !== undefined ? String(Session.characterId) : ""

    signal submitted(string prompt, bool accepted)
    signal referenceSelected(url sourceUrl)
    signal referenceCleared()
    signal referenceFailed(string message)

    spacing: Metrics.spacingSm
    enabled: !root.disabled

    Accessible.role: Accessible.Grouping
    Accessible.name: qsTr("Prompt composer")

    function setPrompt(value) {
        const bounded = String(value).substring(0, root.maximumPromptCharacters)
        root.draft = bounded
        Session.setPrompt(bounded)
    }

    function submit() {
        if (!root.canSubmit)
            return false
        const value = root.draft.trim()
        Session.setPrompt(value)
        const accepted = Session.submitPrompt()
        root.submitted(value, accepted)
        return accepted
    }

    function clearCharacter() {
        if (typeof Session.setCharacterId === "function")
            Session.setCharacterId("")
    }

    function chooseReference(sourceUrl) {
        root.pendingReference = sourceUrl
        root.referencePreviewUrl = sourceUrl
        root.referenceLoading = true
        referenceImage.source = sourceUrl
    }

    function clearReference() {
        Session.clearReferenceImage()
        root.pendingReference = ""
        root.referencePreviewUrl = ""
        root.referenceName = qsTr("Reference image")
        root.referenceLoading = false
        referenceImage.source = ""
        root.referenceCleared()
    }

    function referenceFailure(message) {
        root.referenceLoading = false
        root.pendingReference = ""
        root.referencePreviewUrl = ""
        root.referenceName = qsTr("Reference image")
        referenceImage.source = ""
        root.referenceFailed(message)
        App.notify(message, "error")
    }

    function encodeReference() {
        if (referenceImage.source.toString() !== root.pendingReference.toString())
            return
        const width = Math.round(referenceImage.implicitWidth)
        const height = Math.round(referenceImage.implicitHeight)
        if (width <= 0 || height <= 0 || width > root.maxReferenceDimension || height > root.maxReferenceDimension) {
            root.referenceFailure(qsTr("The reference image dimensions are invalid or exceed 1024 pixels"))
            return
        }
        referenceCanvas.width = width
        referenceCanvas.height = height
        const context = referenceCanvas.getContext("2d")
        context.clearRect(0, 0, width, height)
        context.drawImage(referenceImage, 0, 0, width, height)
        const lowerPath = root.pendingReference.toString().split("?")[0].toLowerCase()
        const mimeType = lowerPath.endsWith(".jpg") || lowerPath.endsWith(".jpeg") ? "image/jpeg" : "image/png"
        const data = referenceCanvas.toDataURL(mimeType)
        if (data.indexOf("data:") !== 0 || data.indexOf(";base64,") < 0) {
            root.referenceFailure(qsTr("The reference image could not be encoded"))
            return
        }
        const sourceUrl = root.pendingReference
        const pieces = sourceUrl.toString().split("/")
        Session.setReferenceImage(data)
        root.referenceLoading = false
        root.pendingReference = ""
        referenceImage.source = ""
        if (String(Session.referenceImage).length === 0 || (Session.errorCode !== undefined && Session.errorCode === "invalid_reference")) {
            root.referenceFailure(Session.lastError.length > 0 ? Session.lastError : qsTr("The reference image was rejected"))
            return
        }
        root.referenceName = decodeURIComponent(pieces[pieces.length - 1])
        root.referenceSelected(sourceUrl)
    }

    Component.onCompleted: root.draft = Session.prompt.substring(0, root.maximumPromptCharacters)

    Connections {
        target: Session

        function onPromptChanged() {
            if (!promptEditor.activeFocus)
                root.draft = Session.prompt.substring(0, root.maximumPromptCharacters)
        }

        function onReferenceImageChanged() {
            if (!root.hasReference) {
                root.referencePreviewUrl = ""
                root.referenceName = qsTr("Reference image")
            }
        }
    }

    Rectangle {
        Layout.fillWidth: true
        Layout.preferredHeight: root.compact ? Metrics.spacing5xl - Metrics.spacingSm : Metrics.spacing4xl
        radius: Metrics.radiusBase
        color: Colors.card
        border.color: promptEditor.activeFocus ? Colors.accent : Colors.inputBorder
        border.width: Metrics.borderWidth

        RowLayout {
            anchors.fill: parent
            anchors.leftMargin: Metrics.spacingMd
            anchors.rightMargin: Metrics.spacingXs
            spacing: Metrics.spacingSm

            Controls.TextArea {
                id: promptEditor

                Layout.fillWidth: true
                Layout.fillHeight: true
                text: root.draft
                placeholderText: root.placeholderText
                wrapMode: Controls.TextArea.Wrap
                color: Colors.foreground
                placeholderTextColor: Colors.mutedForeground
                selectionColor: Colors.accent
                selectedTextColor: Colors.textOnAccent
                font: Theme.fontBody
                background: null
                selectByMouse: true
                Accessible.role: Accessible.EditableText
                Accessible.name: qsTr("Prompt")
                Accessible.description: qsTr("Enter submits the prompt. Shift and Enter adds a new line. Prompts are limited to %1 characters.").arg(root.maximumPromptCharacters)
                onTextEdited: {
                    if (text.length > root.maximumPromptCharacters) {
                        const previousPosition = cursorPosition
                        text = text.substring(0, root.maximumPromptCharacters)
                        cursorPosition = Math.min(previousPosition, root.maximumPromptCharacters)
                    }
                    root.draft = text
                    Session.setPrompt(text)
                }
                Keys.onReturnPressed: function(event) {
                    if (event.modifiers & Qt.ShiftModifier) {
                        event.accepted = false
                        return
                    }
                    event.accepted = true
                    if (root.canSubmit)
                        root.submit()
                }
                Keys.onEnterPressed: function(event) {
                    if (event.modifiers & Qt.ShiftModifier) {
                        event.accepted = false
                        return
                    }
                    event.accepted = true
                    if (root.canSubmit)
                        root.submit()
                }
            }

            Text {
                visible: !root.compact
                text: promptEditor.text.length + "/" + root.maximumPromptCharacters
                color: promptEditor.text.length >= root.maximumPromptCharacters ? Colors.destructive : Colors.mutedForeground
                font: Theme.fontMonoSmall
                Layout.alignment: Qt.AlignBottom
                Layout.bottomMargin: Metrics.spacingSm
            }

            PrimaryButton {
                id: submitButton

                Layout.alignment: Qt.AlignVCenter
                text: qsTr("Send")
                compact: true
                implicitHeight: root.actionHeight
                enabled: root.canSubmit
                accessibleName: qsTr("Send prompt")
                accessibleDescription: Session.active ? qsTr("Send the current prompt to the realtime session") : qsTr("Save the prompt for the next session")
                onClicked: root.submit()
            }
        }
    }

    Flow {
        Layout.fillWidth: true
        spacing: Metrics.spacingMd

        SecondaryButton {
            visible: root.showImageReference
            enabled: !root.referenceLoading
            text: root.hasReference ? qsTr("Replace reference") : qsTr("Image reference")
            compact: true
            implicitHeight: root.actionHeight
            accessibleName: root.hasReference ? qsTr("Replace reference image") : qsTr("Choose reference image")
            accessibleDescription: qsTr("Choose a PNG, JPEG, or WebP image no larger than 1024 pixels per side")
            onClicked: referenceDialog.open()
        }

        Row {
            visible: root.hasReference
            spacing: Metrics.spacingXs
            width: Math.min(root.width, referenceNameText.implicitWidth + removeReferenceButton.implicitWidth + spacing)
            height: root.actionHeight

            Text {
                id: referenceNameText

                width: root.compact ? Math.max(0, parent.width - removeReferenceButton.width - parent.spacing) : referenceNameText.implicitWidth
                anchors.verticalCenter: parent.verticalCenter
                text: root.referenceName
                color: Colors.mutedForeground
                font: Theme.fontSmall
                elide: Text.ElideRight
                textFormat: Text.PlainText
            }

            SecondaryButton {
                id: removeReferenceButton

                text: qsTr("Remove")
                compact: true
                implicitHeight: root.actionHeight
                accessibleName: qsTr("Remove reference image")
                onClicked: root.clearReference()
            }
        }

        Row {
            visible: root.activeCharacterId.length > 0
            spacing: Metrics.spacingXs
            height: root.actionHeight

            Text {
                anchors.verticalCenter: parent.verticalCenter
                text: qsTr("Character: %1").arg(root.activeCharacterId)
                color: Colors.mutedForeground
                font: Theme.fontSmall
                elide: Text.ElideRight
                textFormat: Text.PlainText
            }

            SecondaryButton {
                anchors.verticalCenter: parent.verticalCenter
                text: qsTr("Remove")
                compact: true
                implicitHeight: root.actionHeight
                accessibleName: qsTr("Remove active character")
                accessibleDescription: qsTr("Clear the synchronized character used by the realtime session")
                onClicked: root.clearCharacter()
            }
        }

        Controls.CheckBox {
            visible: root.allowToggleEnhance
            text: root.compact ? qsTr("Enhance") : qsTr("Enhance prompt")
            checked: Session.enhancePrompt
            font: Theme.fontSmall
            implicitHeight: root.actionHeight
            Accessible.role: Accessible.CheckBox
            Accessible.checkable: true
            Accessible.checked: Session.enhancePrompt
            Accessible.name: qsTr("Enhance prompt")
            Accessible.description: qsTr("Let the model expand the submitted prompt")
            onClicked: Session.setEnhancePrompt(checked)
        }

        Controls.CheckBox {
            visible: root.showFastHd
            text: qsTr("Fast HD")
            checked: Session.fastHd
            enabled: !Session.active && !root.disabled
            font: Theme.fontSmall
            implicitHeight: root.actionHeight
            Accessible.role: Accessible.CheckBox
            Accessible.checkable: true
            Accessible.checked: Session.fastHd
            Accessible.name: qsTr("Fast HD mode")
            Accessible.description: Session.active ? qsTr("Disconnect to change speed") : qsTr("Use the HD billing tier with lower latency and higher throughput")
            onClicked: Session.setFastHd(checked)
        }
    }

    FileDialog {
        id: referenceDialog

        title: qsTr("Choose a reference image")
        fileMode: FileDialog.OpenFile
        nameFilters: [qsTr("Images (*.png *.jpg *.jpeg *.webp)")]
        onAccepted: root.chooseReference(selectedFile)
    }

    Image {
        id: referenceImage

        visible: false
        asynchronous: true
        cache: false
        sourceSize: Qt.size(root.maxReferenceDimension, root.maxReferenceDimension)
        onStatusChanged: {
            if (status === Image.Ready)
                root.encodeReference()
            else if (status === Image.Error && root.referenceLoading)
                root.referenceFailure(qsTr("The reference image could not be read"))
        }
    }

    Item {
        Layout.preferredWidth: 0
        Layout.preferredHeight: 0

        Canvas {
            id: referenceCanvas

            visible: false
            width: Metrics.dividerHeight
            height: Metrics.dividerHeight
            renderTarget: Canvas.Image
        }
    }
}
