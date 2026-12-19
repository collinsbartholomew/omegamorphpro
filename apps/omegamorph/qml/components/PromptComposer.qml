import QtQuick
import QtQuick.Controls
import QtQuick.Dialogs
import QtQuick.Layouts
import OmegaMorph

ColumnLayout {
    id: root

    property string draft: ""
    property bool disabled: false
    property bool compact: root.width < Metrics.breakpointSm
    property bool allowToggleEnhance: true
    property bool showImageReference: true
    property bool showFastHd: true
    property int maxReferenceDimension: 1024
    property int maximumPromptCharacters: 3500
    property url pendingReference: ""
    property url referencePreviewUrl: ""
    property string referenceName: qsTr("REFERENCE IMAGE")
    property bool referenceLoading: false
    property string placeholderText: Session.model.indexOf("lucy-2.") === 0 ? qsTr("DESCRIBE HOW YOU WANT TO EDIT THE VIDEO…") : qsTr("DESCRIBE THE STYLE (E.G. CYBERPUNK CITY)")
    readonly property bool hasReference: Session.referenceImage.toString().length > 0
    readonly property int maximumPromptLength: root.maximumPromptCharacters
    readonly property bool canSubmit: !root.disabled && !root.referenceLoading && (root.draft.trim().length > 0 || root.hasReference)
    readonly property string activeCharacterId: Session.characterId !== undefined ? String(Session.characterId) : ""
    readonly property int targetHeight: Platform.mobile ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin

    signal submitted(string prompt, bool accepted)
    signal referenceSelected(url sourceUrl)
    signal referenceCleared()
    signal referenceFailed(string message)

    spacing: Metrics.spacingSm
    enabled: !root.disabled

    Accessible.role: Accessible.Grouping
    Accessible.name: qsTr("PROMPT COMPOSER")

    function setPrompt(value) {
        const bounded = String(value).slice(0, root.maximumPromptLength)
        root.draft = bounded
        Session.setPrompt(bounded)
    }

    function submit() {
        if (!root.canSubmit)
            return false
        const value = root.draft.trim()
        root.setPrompt(value)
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
        root.referenceName = qsTr("REFERENCE IMAGE")
        root.referenceLoading = false
        referenceImage.source = ""
        root.referenceCleared()
    }

    function referenceFailure(message) {
        root.referenceLoading = false
        root.pendingReference = ""
        root.referencePreviewUrl = ""
        root.referenceName = qsTr("REFERENCE IMAGE")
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
            root.referenceFailure(qsTr("THE REFERENCE IMAGE DIMENSIONS ARE INVALID"))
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
            root.referenceFailure(qsTr("THE REFERENCE IMAGE COULD NOT BE ENCODED"))
            return
        }
        const sourceUrl = root.pendingReference
        const pieces = sourceUrl.toString().split("/")
        Session.setReferenceImage(data)
        root.referenceLoading = false
        root.pendingReference = ""
        referenceImage.source = ""
        if (Session.referenceImage.toString().length === 0) {
            root.referenceFailed(Session.lastError.length > 0 ? Session.lastError : qsTr("THE REFERENCE IMAGE WAS REJECTED"))
            return
        }
        root.referenceName = decodeURIComponent(pieces[pieces.length - 1])
        root.referenceSelected(sourceUrl)
    }

    Component.onCompleted: root.draft = Session.prompt.slice(0, root.maximumPromptLength)

    Connections {
        target: Session
        function onPromptChanged() {
            if (!promptEditor.activeFocus)
                root.draft = Session.prompt.slice(0, root.maximumPromptLength)
        }
        function onReferenceImageChanged() {
            if (!root.hasReference) {
                root.referencePreviewUrl = ""
                root.referenceName = qsTr("REFERENCE IMAGE")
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

            ScrollView {
                id: promptScroll

                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.preferredWidth: 0
                clip: true
                contentWidth: width
                ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
                ScrollBar.vertical: StyledScrollBar {}

                TextArea {
                    id: promptEditor

                    width: promptScroll.width
                    implicitWidth: 0
                    height: Math.max(promptScroll.availableHeight, implicitHeight)
                    rightPadding: Metrics.scrollBarSize
                    text: root.draft
                    placeholderText: ""
                    wrapMode: TextArea.Wrap
                    color: Colors.foreground
                    placeholderTextColor: Colors.mutedForeground
                    selectionColor: Colors.accent
                    selectedTextColor: Colors.textOnAccent
                    font: Theme.fontBody
                    background: null
                    selectByMouse: true
                    Accessible.role: Accessible.EditableText

                    Text {
                        x: promptEditor.leftPadding
                        y: promptEditor.topPadding
                        width: Math.max(0, promptEditor.width - promptEditor.leftPadding - promptEditor.rightPadding)
                        height: Math.max(0, promptEditor.height - promptEditor.topPadding - promptEditor.bottomPadding)
                        visible: promptEditor.text.length === 0
                        text: root.placeholderText
                        color: Colors.mutedForeground
                        font: promptEditor.font
                        wrapMode: Text.Wrap
                        elide: Text.ElideRight
                        textFormat: Text.PlainText
                        clip: true
                        Accessible.ignored: true
                    }

                    Accessible.name: qsTr("PROMPT")
                    Accessible.description: qsTr("ENTER SUBMITS THE PROMPT. SHIFT AND ENTER ADDS A NEW LINE. PROMPTS ARE LIMITED TO %1 CHARACTERS.").arg(root.maximumPromptLength)
                    onTextEdited: {
                        const bounded = text.slice(0, root.maximumPromptLength)
                        root.setPrompt(bounded)
                        if (text.length > root.maximumPromptLength) {
                            const position = Math.min(cursorPosition, bounded.length)
                            text = bounded
                            cursorPosition = position
                        }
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
            }

            Text {
                visible: !root.compact
                text: promptEditor.text.length + "/" + root.maximumPromptLength
                color: promptEditor.text.length >= root.maximumPromptLength ? Colors.destructive : Colors.mutedForeground
                font: Theme.fontMonoSmall
                Layout.alignment: Qt.AlignBottom
                Layout.bottomMargin: Metrics.spacingSm
                textFormat: Text.PlainText
            }

            PrimaryButton {
                id: submitButton
                Layout.alignment: Qt.AlignVCenter
                Layout.minimumWidth: root.targetHeight
                Layout.minimumHeight: root.targetHeight
                text: qsTr("SEND")
                enabled: root.canSubmit
                accessibleName: qsTr("SEND PROMPT")
                accessibleDescription: Session.active ? qsTr("SEND THE CURRENT PROMPT TO THE REALTIME SESSION") : qsTr("SAVE THE PROMPT FOR THE NEXT SESSION")
                onClicked: root.submit()
            }
        }
    }

    Flow {
        Layout.fillWidth: true
        spacing: Metrics.spacingMd

        SecondaryButton {
            id: referenceButton

            visible: root.showImageReference
            width: Math.min(parent.width, Math.max(implicitWidth, root.targetHeight))
            height: Math.max(implicitHeight, root.targetHeight)
            enabled: !root.referenceLoading
            text: root.hasReference ? qsTr("REPLACE REFERENCE") : qsTr("IMAGE REFERENCE")
            font: Theme.fontButton
            accessibleName: root.hasReference ? qsTr("REPLACE REFERENCE IMAGE") : qsTr("CHOOSE REFERENCE IMAGE")
            accessibleDescription: qsTr("CHOOSE A PNG, JPEG, OR WEBP IMAGE")
            Keys.onReturnPressed: function(event) {
                if (!event.isAutoRepeat && referenceButton.enabled)
                    referenceButton.clicked();
                event.accepted = referenceButton.enabled;
            }
            Keys.onEnterPressed: function(event) {
                if (!event.isAutoRepeat && referenceButton.enabled)
                    referenceButton.clicked();
                event.accepted = referenceButton.enabled;
            }
            onClicked: referenceDialog.open()
        }

        Row {
            visible: root.hasReference
            spacing: Metrics.spacingXs
            width: root.compact ? parent.width : Math.min(parent.width, referenceNameText.implicitWidth + removeReferenceButton.implicitWidth + spacing)
            height: root.targetHeight

            Text {
                id: referenceNameText

                width: root.compact ? Math.max(0, parent.width - removeReferenceButton.width - parent.spacing) : Math.min(Metrics.sidebarWidth, referenceNameText.implicitWidth)
                anchors.verticalCenter: parent.verticalCenter
                text: root.referenceName
                color: Colors.mutedForeground
                font: Theme.fontSmall
                elide: Text.ElideRight
                textFormat: Text.PlainText
            }

            Button {
                id: removeReferenceButton

                width: Math.min(parent.width, Math.max(implicitWidth, root.targetHeight))
                height: Math.max(implicitHeight, root.targetHeight)
                text: qsTr("REMOVE")
                font: Theme.fontButton
                Accessible.role: Accessible.Button
                Accessible.name: qsTr("REMOVE REFERENCE IMAGE")
                Keys.onReturnPressed: function(event) {
                    if (!event.isAutoRepeat && removeReferenceButton.enabled)
                        removeReferenceButton.clicked();
                    event.accepted = removeReferenceButton.enabled;
                }
                Keys.onEnterPressed: function(event) {
                    if (!event.isAutoRepeat && removeReferenceButton.enabled)
                        removeReferenceButton.clicked();
                    event.accepted = removeReferenceButton.enabled;
                }
                onClicked: root.clearReference()
            }
        }

        Row {
            visible: root.activeCharacterId.length > 0
            spacing: Metrics.spacingXs
            width: root.compact ? parent.width : Math.min(parent.width, characterNameText.implicitWidth + removeCharacterButton.implicitWidth + spacing)
            height: root.targetHeight

            Text {
                id: characterNameText

                width: root.compact ? Math.max(0, parent.width - removeCharacterButton.width - parent.spacing) : Math.min(Metrics.sidebarWidth, characterNameText.implicitWidth)
                anchors.verticalCenter: parent.verticalCenter
                text: qsTr("CHARACTER: %1").arg(root.activeCharacterId)
                color: Colors.mutedForeground
                font: Theme.fontSmall
                elide: Text.ElideRight
                textFormat: Text.PlainText
            }

            Button {
                id: removeCharacterButton

                width: Math.min(parent.width, Math.max(implicitWidth, root.targetHeight))
                height: Math.max(implicitHeight, root.targetHeight)
                text: qsTr("REMOVE")
                font: Theme.fontButton
                Accessible.role: Accessible.Button
                Accessible.name: qsTr("REMOVE ACTIVE CHARACTER")
                Accessible.description: qsTr("CLEAR THE SYNCHRONIZED CHARACTER USED BY THE REALTIME SESSION")
                Keys.onReturnPressed: function(event) {
                    if (!event.isAutoRepeat && removeCharacterButton.enabled)
                        removeCharacterButton.clicked();
                    event.accepted = removeCharacterButton.enabled;
                }
                Keys.onEnterPressed: function(event) {
                    if (!event.isAutoRepeat && removeCharacterButton.enabled)
                        removeCharacterButton.clicked();
                    event.accepted = removeCharacterButton.enabled;
                }
                onClicked: root.clearCharacter()
            }
        }

        CheckBox {
            visible: root.allowToggleEnhance
            width: Math.min(parent.width, Math.max(implicitWidth, root.targetHeight))
            height: Math.max(implicitHeight, root.targetHeight)
            text: root.compact ? qsTr("ENHANCE") : qsTr("ENHANCE PROMPT")
            checked: Session.enhancePrompt
            font: Theme.fontButton
            Accessible.role: Accessible.CheckBox
            Accessible.checkable: true
            Accessible.checked: Session.enhancePrompt
            Accessible.name: qsTr("ENHANCE PROMPT")
            Accessible.description: qsTr("LET THE MODEL EXPAND THE SUBMITTED PROMPT")
            onClicked: Session.setEnhancePrompt(checked)
        }

        CheckBox {
            visible: root.showFastHd
            width: Math.min(parent.width, Math.max(implicitWidth, root.targetHeight))
            height: Math.max(implicitHeight, root.targetHeight)
            text: qsTr("FAST HD")
            checked: Session.fastHd
            enabled: !Session.active && !root.disabled
            font: Theme.fontButton
            Accessible.role: Accessible.CheckBox
            Accessible.checkable: true
            Accessible.checked: Session.fastHd
            Accessible.name: qsTr("FAST HD MODE")
            Accessible.description: Session.active ? qsTr("DISCONNECT TO CHANGE SPEED") : qsTr("USE THE HD TIER WITH LOWER LATENCY AND HIGHER THROUGHPUT")
            onClicked: Session.setFastHd(checked)
        }
    }

    FileDialog {
        id: referenceDialog
        title: qsTr("CHOOSE A REFERENCE IMAGE")
        fileMode: FileDialog.OpenFile
        nameFilters: [qsTr("IMAGES (*.PNG *.JPG *.JPEG *.WEBP)")]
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
                root.referenceFailure(qsTr("THE REFERENCE IMAGE COULD NOT BE READ"))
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
