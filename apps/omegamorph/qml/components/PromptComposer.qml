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
    property url pendingReference: ""
    property url referencePreviewUrl: ""
    property string referenceName: qsTr("Reference image")
    property bool referenceLoading: false
    property string placeholderText: Session.model.indexOf("lucy-2.") === 0 ? qsTr("Describe how you want to edit the video…") : qsTr("Describe the style (e.g. Cyberpunk city)")
    readonly property bool hasReference: Session.referenceImage.toString().length > 0
    readonly property int maximumPromptLength: 3500
    readonly property bool canSubmit: !root.disabled && !root.referenceLoading && (root.draft.trim().length > 0 || root.hasReference)
    readonly property int targetHeight: Platform.mobile ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin

    signal submitted(string prompt, bool accepted)
    signal referenceSelected(url sourceUrl)
    signal referenceCleared()
    signal referenceFailed(string message)

    spacing: Metrics.spacingSm
    enabled: !root.disabled

    Accessible.role: Accessible.Grouping
    Accessible.name: qsTr("Prompt composer")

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
            root.referenceFailure(qsTr("The reference image dimensions are invalid"))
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
        if (Session.referenceImage.toString().length === 0) {
            root.referenceFailed(Session.lastError.length > 0 ? Session.lastError : qsTr("The reference image was rejected"))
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
                root.referenceName = qsTr("Reference image")
            }
        }
    }

    Rectangle {
        Layout.fillWidth: true
        Layout.preferredHeight: root.compact ? 72 : 64
        radius: Metrics.radiusBase
        color: Colors.card
        border.color: promptEditor.activeFocus ? Colors.accent : Colors.inputBorder
        border.width: 1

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

                    Accessible.name: qsTr("Prompt")
                    Accessible.description: qsTr("Enter submits the prompt. Shift and Enter adds a new line.")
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
            }

            Button {
                id: submitButton
                Layout.alignment: Qt.AlignVCenter
                Layout.minimumWidth: root.targetHeight
                Layout.minimumHeight: root.targetHeight
                text: qsTr("Send")
                font: Theme.fontSmall
                enabled: root.canSubmit
                Accessible.name: qsTr("Send prompt")
                Accessible.description: Session.active ? qsTr("Send the current prompt to the realtime session") : qsTr("Save the prompt for the next session")
                onClicked: root.submit()
                background: Rectangle {
                    color: !submitButton.enabled ? Colors.secondary : submitButton.down ? Colors.mutedSurface : Colors.primary
                    radius: Metrics.radiusBase
                    border.color: submitButton.activeFocus ? Colors.accent : Colors.border
                    border.width: 1
                }
                contentItem: Text {
                    text: submitButton.text
                    font: submitButton.font
                    color: submitButton.enabled ? Colors.textOnPrimary : Colors.mutedForeground
                    horizontalAlignment: Text.AlignHCenter
                    verticalAlignment: Text.AlignVCenter
                    elide: Text.ElideRight
                    textFormat: Text.PlainText
                }
            }
        }
    }

    Flow {
        Layout.fillWidth: true
        spacing: Metrics.spacingMd

        Button {
            visible: root.showImageReference
            width: Math.min(parent.width, Math.max(implicitWidth, root.targetHeight))
            height: Math.max(implicitHeight, root.targetHeight)
            enabled: !root.referenceLoading
            text: root.hasReference ? qsTr("Replace reference") : qsTr("Image reference")
            font: Theme.fontSmall
            Accessible.name: root.hasReference ? qsTr("Replace reference image") : qsTr("Choose reference image")
            Accessible.description: qsTr("Choose a PNG, JPEG, or WebP image")
            onClicked: referenceDialog.open()
        }

        Row {
            visible: root.hasReference
            spacing: Metrics.spacingXs
            width: root.compact ? parent.width : Math.min(parent.width, referenceNameText.contentWidth + removeReferenceButton.implicitWidth + spacing)
            height: root.targetHeight

            Text {
                id: referenceNameText

                width: root.compact ? Math.max(0, parent.width - removeReferenceButton.width - parent.spacing) : Math.min(Metrics.sidebarWidth, contentWidth)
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
                text: qsTr("Remove")
                font: Theme.fontSmall
                Accessible.name: qsTr("Remove reference image")
                onClicked: root.clearReference()
            }
        }

        CheckBox {
            visible: root.allowToggleEnhance
            width: Math.min(parent.width, Math.max(implicitWidth, root.targetHeight))
            height: Math.max(implicitHeight, root.targetHeight)
            text: root.compact ? qsTr("Enhance") : qsTr("Enhance prompt")
            checked: Session.enhancePrompt
            font: Theme.fontSmall
            Accessible.name: qsTr("Enhance prompt")
            Accessible.description: qsTr("Let the model expand the submitted prompt")
            onClicked: Session.setEnhancePrompt(checked)
        }

        CheckBox {
            visible: root.showFastHd
            width: Math.min(parent.width, Math.max(implicitWidth, root.targetHeight))
            height: Math.max(implicitHeight, root.targetHeight)
            text: qsTr("Fast HD")
            checked: Session.fastHd
            enabled: !Session.active && !root.disabled
            font: Theme.fontSmall
            Accessible.name: qsTr("Fast HD mode")
            Accessible.description: Session.active ? qsTr("Disconnect to change speed") : qsTr("Use the HD tier with lower latency and higher throughput")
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
            width: 1
            height: 1
            renderTarget: Canvas.Image
        }
    }
}
