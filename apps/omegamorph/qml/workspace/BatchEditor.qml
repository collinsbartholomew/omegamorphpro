pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Controls
import QtQuick.Dialogs
import QtQuick.Layouts

FocusScope {
    id: root

    property string modelFamily: ""
    property var registry: null
    property string surface: "batch"
    property string currentVersion: ""
    property var version: null
    property var selectedVersion: null
    property url inputVideo: ""
    property string inputName: ""
    property int inputBytes: 0
    property string inputError: ""
    property url referenceImage: ""
    property string referenceName: ""
    property string referenceError: ""
    property string prompt: ""
    property string validationError: ""
    property string statusMessage: ""
    property string generationState: "unavailable"
    property real generationProgress: 0
    property url outputUrl: ""
    property string feedback: ""
    property bool validationAttempted: false

    readonly property bool compact: width < Metrics.mobileBreakpoint
    readonly property int editorMargin: root.compact ? Metrics.pagePaddingMobile : Metrics.spacingXl
    readonly property var resolvedVersion: resolveVersion()
    readonly property string disabledReason: resolveDisabledReason()
    readonly property bool inputReady: root.inputVideo.toString().length > 0 && root.inputError.length === 0
    readonly property bool supportsReference: root.resolvedVersion !== null && root.resolvedVersion.supportsReferenceImages === true
    readonly property bool referenceReady: root.supportsReference && root.referenceImage.toString().length > 0 && root.referenceError.length === 0
    readonly property bool instructionsRequired: !root.referenceReady
    readonly property int maximumPromptLength: 3500
    readonly property string requirementText: root.supportsReference
        ? qsTr("SUPPLY AN INPUT VIDEO AND EITHER EDITING INSTRUCTIONS OR A GARMENT REFERENCE. GENERATION REMAINS UNAVAILABLE UNDER THE CURRENT BACKEND CONTRACT.")
        : qsTr("SUPPLY AN MP4, WEBM, OR MOV INPUT VIDEO AND EDITING INSTRUCTIONS.")

        
    function versions() {
        if (!root.registry)
            return []
        if (root.registry.versions !== undefined && root.registry.versions.length !== undefined)
            return root.registry.versions
        if (root.registry.length !== undefined)
            return root.registry
        return []
    }

    function resolveVersion() {
        if (root.selectedVersion !== null && root.selectedVersion !== undefined && typeof root.selectedVersion === "object")
            return root.selectedVersion
        if (root.version !== null && root.version !== undefined && typeof root.version === "object")
            return root.version
        const wanted = root.currentVersion
        const available = versions()
        let fallback = null
        for (let index = 0; index < available.length; ++index) {
            const candidate = available[index]
            if (candidate.surface !== undefined && candidate.surface !== "batch")
                continue
            if (fallback === null)
                fallback = candidate
            if (wanted.length > 0 && candidate.id === wanted)
                return candidate
            if (candidate.id === root.registry.defaultBatchVersion || candidate.id === root.registry.defaultVersion)
                fallback = candidate
        }
        return fallback
    }

    function resolveDisabledReason() {
        const candidate = root.resolvedVersion
        if (candidate !== null && candidate !== undefined) {
            if (candidate.generationDisabledReason !== undefined && String(candidate.generationDisabledReason).length > 0)
                return String(candidate.generationDisabledReason)
            if (candidate.api !== undefined && candidate.api !== null && candidate.api.endpoints !== undefined) {
                for (let index = 0; index < candidate.api.endpoints.length; ++index) {
                    const reason = candidate.api.endpoints[index].unavailableReason
                    if (reason !== undefined && String(reason).length > 0)
                        return String(reason)
                }
            }
        }
        return qsTr("BATCH GENERATION IS UNAVAILABLE UNTIL THE RUST BACKEND EXPOSES A SUPPORTED JOB CONTRACT.")
    }

    function chooseVideo(url) {
        root.inputError = ""
        root.validationError = ""
        const inspection = Media.inspectUpload(url)
        if (!inspection.valid) {
            root.inputVideo = ""
            root.inputName = ""
            root.inputBytes = 0
            root.inputError = inspection.message.length > 0 ? inspection.message : qsTr("THE SELECTED VIDEO IS INVALID")
            return false
        }
        root.inputVideo = inspection.url
        root.inputName = inspection.fileName
        root.inputBytes = inspection.bytes
        root.statusMessage = qsTr("INPUT IS READY. GENERATION REMAINS UNAVAILABLE UNDER THE CURRENT BACKEND CONTRACT.")
        return true
    }

    function clearVideo() {
        root.inputVideo = ""
        root.inputName = ""
        root.inputBytes = 0
        root.inputError = ""
        root.validationError = ""
    }

    function formatBytes(value) {
        if (value >= 1048576)
            return (value / 1048576).toFixed(1) + qsTr(" MIB")
        if (value >= 1024)
            return (value / 1024).toFixed(1) + qsTr(" KIB")
        return value + qsTr(" B")
    }

    function chooseReference(url) {
        root.validationError = ""
        const lower = url.toString().toLowerCase()
        if (!lower.endsWith(".png") && !lower.endsWith(".jpg") && !lower.endsWith(".jpeg") && !lower.endsWith(".webp")) {
            root.referenceError = qsTr("CHOOSE A PNG, JPEG, OR WEBP GARMENT IMAGE")
            return false
        }
        root.referenceError = ""
        root.referenceName = url.toString().substring(url.toString().lastIndexOf("/") + 1)
        root.referenceImage = url
        return true
    }

    function clearReference() {
        root.referenceImage = ""
        root.referenceName = ""
        root.referenceError = ""
        root.validationError = ""
    }

    function validate() {
        root.validationAttempted = true
        root.validationError = ""
        if (!root.inputReady) {
            root.validationError = root.inputError.length > 0 ? root.inputError : qsTr("CHOOSE A VALID INPUT VIDEO")
            return false
        }
        if (root.instructionsRequired && root.prompt.trim().length === 0) {
            root.validationError = root.supportsReference
                ? qsTr("ENTER EDITING INSTRUCTIONS OR CHOOSE A GARMENT REFERENCE")
                : qsTr("ENTER EDITING INSTRUCTIONS FOR THE BATCH JOB")
            return false
        }
        return true
    }

    function confirmUnavailable() {
        root.validate()
        root.statusMessage = root.disabledReason
    }

    Accessible.role: Accessible.Grouping
    Accessible.name: qsTr("BATCH EDITOR")
    Accessible.description: root.disabledReason

    FileDialog {
        id: videoDialog
        title: qsTr("CHOOSE AN INPUT VIDEO")
        nameFilters: [qsTr("VIDEO FILES (*.MP4 *.WEBM *.MOV)")]
        fileMode: FileDialog.OpenFile
        onAccepted: root.chooseVideo(selectedFile)
    }

    FileDialog {
        id: referenceDialog
        title: qsTr("CHOOSE A GARMENT REFERENCE")
        nameFilters: [qsTr("IMAGES (*.PNG *.JPG *.JPEG *.WEBP)")]
        fileMode: FileDialog.OpenFile
        onAccepted: root.chooseReference(selectedFile)
    }

    Image {
        id: referenceDecoder
        visible: false
        asynchronous: true
        source: root.referenceImage
        sourceSize.width: Metrics.referenceImageSize
        sourceSize.height: Metrics.referenceImageSize
        onStatusChanged: {
            if (status === Image.Error) {
                    root.referenceImage = ""
                    root.referenceError = qsTr("THE GARMENT IMAGE COULD NOT BE DECODED")
            }
        }
    }

    Flickable {
        anchors.fill: parent
        clip: true
        contentWidth: width
        contentHeight: editorColumn.implicitHeight + 2 * root.editorMargin
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height
        ScrollBar.vertical: StyledScrollBar {
            accessibleName: qsTr("BATCH EDITOR SCROLL BAR")
        }

        ColumnLayout {
            id: editorColumn
            x: root.editorMargin
            y: root.editorMargin
            width: Math.max(0, parent.width - 2 * root.editorMargin)
            spacing: Metrics.spacingXl

            SectionHeader {
                Layout.fillWidth: true
                title: qsTr("BATCH EDITOR")
                description: root.resolvedVersion !== null && root.resolvedVersion.dropdownLabel !== undefined
                    ? root.resolvedVersion.dropdownLabel : root.modelFamily
            }

            Card {
                Layout.fillWidth: true
                contentPadding: root.compact ? Metrics.cardPaddingCompact : Metrics.cardPadding

                ColumnLayout {
                    width: parent.width
                    height: implicitHeight
                    spacing: Metrics.spacingMd

                    Badge {
                        text: qsTr("CONTRACT")
                        variant: "secondary"
                        Accessible.name: qsTr("BACKEND CONTRACT LIMITATION")
                    }

                    Text {
                        Layout.fillWidth: true
                        text: root.disabledReason
                        color: Colors.warning
                        font: Theme.fontBody
                        wrapMode: Text.WordWrap
                        textFormat: Text.PlainText
                    }

                    Text {
                        Layout.fillWidth: true
                        text: root.requirementText
                        color: Colors.mutedForeground
                        font: Theme.fontSmall
                        wrapMode: Text.WordWrap
                        textFormat: Text.PlainText
                    }
                }
            }

            SectionHeader {
                Layout.fillWidth: true
                title: qsTr("INPUT VIDEO")
                description: qsTr("MP4, WEBM, OR MOV, UP TO 500 MIB")
            }

            GridLayout {
                Layout.fillWidth: true
                columns: root.compact ? 1 : 3
                columnSpacing: Metrics.spacingMd
                rowSpacing: Metrics.spacingMd

                SecondaryButton {
                    Layout.fillWidth: root.compact
                    Layout.preferredHeight: root.compact ? Metrics.minimumTouchTarget : implicitHeight
                    text: root.inputReady ? qsTr("REPLACE VIDEO") : qsTr("CHOOSE VIDEO")
                    accessibleName: qsTr("CHOOSE BATCH INPUT VIDEO")
                    onClicked: videoDialog.open()
                }

                SecondaryButton {
                    Layout.fillWidth: root.compact
                    Layout.preferredHeight: root.compact ? Metrics.minimumTouchTarget : implicitHeight
                    visible: root.inputReady
                    text: qsTr("CLEAR")
                    accessibleName: qsTr("CLEAR BATCH INPUT VIDEO")
                    onClicked: root.clearVideo()
                }

                Text {
                    Layout.fillWidth: true
                    visible: root.inputReady
                    text: root.inputName + " · " + root.formatBytes(root.inputBytes)
                    color: Colors.mutedForeground
                    font: Theme.fontSmall
                    elide: Text.ElideMiddle
                    textFormat: Text.PlainText
                }
            }

            Text {
                Layout.fillWidth: true
                visible: root.inputError.length > 0 || root.validationAttempted && root.validationError.length > 0
                text: root.inputError.length > 0 ? root.inputError : root.validationError
                color: Colors.destructive
                font: Theme.fontSmall
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
                Accessible.role: Accessible.AlertMessage
                Accessible.name: text
            }

            GridLayout {
                Layout.fillWidth: true
                visible: root.supportsReference
                columns: root.compact ? 1 : 3
                columnSpacing: Metrics.spacingMd
                rowSpacing: Metrics.spacingMd

                SecondaryButton {
                    Layout.fillWidth: root.compact
                    Layout.preferredHeight: root.compact ? Metrics.minimumTouchTarget : implicitHeight
                    text: root.referenceReady ? qsTr("REPLACE GARMENT") : qsTr("CHOOSE GARMENT")
                    accessibleName: qsTr("CHOOSE GARMENT REFERENCE IMAGE")
                    onClicked: referenceDialog.open()
                }

                SecondaryButton {
                    Layout.fillWidth: root.compact
                    Layout.preferredHeight: root.compact ? Metrics.minimumTouchTarget : implicitHeight
                    visible: root.referenceReady
                    text: qsTr("CLEAR GARMENT")
                    accessibleName: qsTr("CLEAR GARMENT REFERENCE IMAGE")
                    onClicked: root.clearReference()
                }

                Text {
                    Layout.fillWidth: true
                    visible: root.referenceReady
                    text: root.referenceName
                    color: Colors.mutedForeground
                    font: Theme.fontSmall
                    elide: Text.ElideMiddle
                    textFormat: Text.PlainText
                }
            }

            Text {
                Layout.fillWidth: true
                visible: root.referenceError.length > 0
                text: root.referenceError
                color: Colors.destructive
                font: Theme.fontSmall
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
            }

            FormField {
                id: promptField
                Layout.fillWidth: true
                label: qsTr("EDITING INSTRUCTIONS")
                placeholder: qsTr("DESCRIBE THE TRANSFORMATION FOR THE ENTIRE VIDEO…")
                value: root.prompt
                multiline: true
                controlHeight: 132
                errorText: root.validationAttempted && root.instructionsRequired && root.prompt.trim().length === 0 ? qsTr("EDITING INSTRUCTIONS OR A GARMENT REFERENCE ARE REQUIRED") : ""
                onEdited: function(value) {
                    root.prompt = value.slice(0, root.maximumPromptLength)
                }
            }

            Text {
                Layout.alignment: Qt.AlignRight
                text: root.prompt.length + "/" + root.maximumPromptLength
                color: root.prompt.length >= root.maximumPromptLength ? Colors.destructive : Colors.mutedForeground
                font: Theme.fontMonoSmall
                textFormat: Text.PlainText
            }

            GridLayout {
                Layout.fillWidth: true
                columns: root.compact ? 1 : 2
                columnSpacing: Metrics.spacingMd
                rowSpacing: Metrics.spacingMd

                SecondaryButton {
                    Layout.fillWidth: root.compact
                    Layout.preferredHeight: root.compact ? Metrics.minimumTouchTarget : implicitHeight
                    text: qsTr("VALIDATE INPUT")
                    accessibleName: qsTr("VALIDATE BATCH INPUT WITHOUT GENERATING")
                    onClicked: root.confirmUnavailable()
                }

                PrimaryButton {
                    Layout.fillWidth: root.compact
                    Layout.preferredHeight: root.compact ? Metrics.minimumTouchTarget : implicitHeight
                    enabled: false
                    text: qsTr("GENERATE BATCH VIDEO")
                    accessibleName: qsTr("BATCH GENERATION UNAVAILABLE")
                    accessibleDescription: root.disabledReason
                }
            }

            Card {
                Layout.fillWidth: true
                contentPadding: root.compact ? Metrics.cardPaddingCompact : Metrics.cardPadding

                ColumnLayout {
                    width: parent.width
                    height: implicitHeight
                    spacing: Metrics.spacingSm

                    Text {
                        Layout.fillWidth: true
                        text: qsTr("GENERATION STATUS")
                        color: Colors.foreground
                        font: Theme.fontStrong
                        textFormat: Text.PlainText
                    }

                    Text {
                        Layout.fillWidth: true
                        text: root.statusMessage.length > 0 ? root.statusMessage : root.disabledReason
                        color: Colors.mutedForeground
                        font: Theme.fontBody
                        wrapMode: Text.WordWrap
                        textFormat: Text.PlainText
                        Accessible.role: Accessible.StatusBar
                        Accessible.name: text
                    }

                    Text {
                        Layout.fillWidth: true
                        text: qsTr("PROGRESS: UNAVAILABLE")
                        color: Colors.mutedForeground
                        font: Theme.fontSmall
                        textFormat: Text.PlainText
                    }
                }
            }

            EmptyState {
                Layout.fillWidth: true
                title: qsTr("NO BATCH OUTPUT")
                body: qsTr("NO FILE HAS BEEN GENERATED. THE CURRENT BACKEND EXPOSES NO BATCH-JOB ENDPOINT, SO QUEUED PROGRESS AND OUTPUT ARE NEVER SIMULATED.")
            }

            FormField {
                Layout.fillWidth: true
                enabled: false
                label: qsTr("GENERATION FEEDBACK (UNAVAILABLE)")
                placeholder: qsTr("FEEDBACK BECOMES AVAILABLE ONLY AFTER A SUPPORTED BATCH-JOB CONTRACT EXISTS.")
                value: root.feedback
                multiline: true
                controlHeight: 88
            }
        }
    }
}
