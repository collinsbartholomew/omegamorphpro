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
        ? qsTr("Supply an input video and either editing instructions or a garment reference. Generation remains unavailable under the current backend contract.")
        : qsTr("Supply an MP4, WebM, or MOV input video and editing instructions.")

    signal validationRequested()
    signal unavailableConfirmed(string reason)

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
        return qsTr("Batch generation is unavailable until the Rust backend exposes a supported job contract.")
    }

    function chooseVideo(url) {
        root.inputError = ""
        root.validationError = ""
        const inspection = Media.inspectUpload(url)
        if (!inspection.valid) {
            root.inputVideo = ""
            root.inputName = ""
            root.inputBytes = 0
            root.inputError = inspection.message.length > 0 ? inspection.message : qsTr("The selected video is invalid")
            return false
        }
        root.inputVideo = inspection.url
        root.inputName = inspection.fileName
        root.inputBytes = inspection.bytes
        root.statusMessage = qsTr("Input is ready. Generation remains unavailable under the current backend contract.")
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
            return (value / 1048576).toFixed(1) + " MiB"
        if (value >= 1024)
            return (value / 1024).toFixed(1) + " KiB"
        return value + " B"
    }

    function chooseReference(url) {
        root.validationError = ""
        const lower = url.toString().toLowerCase()
        if (!lower.endsWith(".png") && !lower.endsWith(".jpg") && !lower.endsWith(".jpeg") && !lower.endsWith(".webp")) {
            root.referenceError = qsTr("Choose a PNG, JPEG, or WebP garment image")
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
            root.validationError = root.inputError.length > 0 ? root.inputError : qsTr("Choose a valid input video")
            return false
        }
        if (root.instructionsRequired && root.prompt.trim().length === 0) {
            root.validationError = root.supportsReference
                ? qsTr("Enter editing instructions or choose a garment reference")
                : qsTr("Enter editing instructions for the batch job")
            return false
        }
        root.validationRequested()
        return true
    }

    function confirmUnavailable() {
        root.validate()
        root.statusMessage = root.disabledReason
        root.unavailableConfirmed(root.disabledReason)
    }

    Accessible.role: Accessible.Grouping
    Accessible.name: qsTr("Batch editor")
    Accessible.description: root.disabledReason

    FileDialog {
        id: videoDialog
        title: qsTr("Choose an input video")
        nameFilters: [qsTr("Video files (*.mp4 *.webm *.mov)")]
        fileMode: FileDialog.OpenFile
        onAccepted: root.chooseVideo(selectedFile)
    }

    FileDialog {
        id: referenceDialog
        title: qsTr("Choose a garment reference")
        nameFilters: [qsTr("Images (*.png *.jpg *.jpeg *.webp)")]
        fileMode: FileDialog.OpenFile
        onAccepted: root.chooseReference(selectedFile)
    }

    Image {
        id: referenceDecoder
        visible: false
        source: root.referenceImage
        sourceSize.width: 256
        sourceSize.height: 256
        onStatusChanged: {
            if (status === Image.Error) {
                    root.referenceImage = ""
                    root.referenceError = qsTr("The garment image could not be decoded")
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
            accessibleName: qsTr("Batch editor scroll bar")
        }

        ColumnLayout {
            id: editorColumn
            x: root.editorMargin
            y: root.editorMargin
            width: Math.max(0, parent.width - 2 * root.editorMargin)
            spacing: Metrics.spacingXl

            SectionHeader {
                Layout.fillWidth: true
                title: qsTr("Batch editor")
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
                        Accessible.name: qsTr("Backend contract limitation")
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
                title: qsTr("Input video")
                description: qsTr("MP4, WebM, or MOV, up to 500 MiB")
            }

            GridLayout {
                Layout.fillWidth: true
                columns: root.compact ? 1 : 3
                columnSpacing: Metrics.spacingMd
                rowSpacing: Metrics.spacingMd

                SecondaryButton {
                    Layout.fillWidth: root.compact
                    Layout.preferredHeight: root.compact ? Metrics.minimumTouchTarget : implicitHeight
                    text: root.inputReady ? qsTr("Replace video") : qsTr("Choose video")
                    accessibleName: qsTr("Choose batch input video")
                    onClicked: videoDialog.open()
                }

                SecondaryButton {
                    Layout.fillWidth: root.compact
                    Layout.preferredHeight: root.compact ? Metrics.minimumTouchTarget : implicitHeight
                    visible: root.inputReady
                    text: qsTr("Clear")
                    accessibleName: qsTr("Clear batch input video")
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
                    text: root.referenceReady ? qsTr("Replace garment") : qsTr("Choose garment")
                    accessibleName: qsTr("Choose garment reference image")
                    onClicked: referenceDialog.open()
                }

                SecondaryButton {
                    Layout.fillWidth: root.compact
                    Layout.preferredHeight: root.compact ? Metrics.minimumTouchTarget : implicitHeight
                    visible: root.referenceReady
                    text: qsTr("Clear garment")
                    accessibleName: qsTr("Clear garment reference image")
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
                label: qsTr("Editing instructions")
                placeholder: qsTr("Describe the transformation for the entire video…")
                value: root.prompt
                multiline: true
                controlHeight: 132
                errorText: root.validationAttempted && root.instructionsRequired && root.prompt.trim().length === 0 ? qsTr("Editing instructions or a garment reference are required") : ""
                onEdited: function(value) {
                    root.prompt = value.slice(0, root.maximumPromptLength)
                }
            }

            Text {
                Layout.alignment: Qt.AlignRight
                text: root.prompt.length + "/" + root.maximumPromptLength
                color: root.prompt.length >= root.maximumPromptLength ? Colors.destructive : Colors.mutedForeground
                font: Theme.fontMonoSmall
            }

            GridLayout {
                Layout.fillWidth: true
                columns: root.compact ? 1 : 2
                columnSpacing: Metrics.spacingMd
                rowSpacing: Metrics.spacingMd

                SecondaryButton {
                    Layout.fillWidth: root.compact
                    Layout.preferredHeight: root.compact ? Metrics.minimumTouchTarget : implicitHeight
                    text: qsTr("Validate input")
                    accessibleName: qsTr("Validate batch input without generating")
                    onClicked: root.confirmUnavailable()
                }

                PrimaryButton {
                    Layout.fillWidth: root.compact
                    Layout.preferredHeight: root.compact ? Metrics.minimumTouchTarget : implicitHeight
                    enabled: false
                    text: qsTr("Generate batch video")
                    accessibleName: qsTr("Batch generation unavailable")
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
                        text: qsTr("Generation status")
                        color: Colors.foreground
                        font: Theme.fontStrong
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
                        text: qsTr("Progress: unavailable")
                        color: Colors.mutedForeground
                        font: Theme.fontSmall
                    }
                }
            }

            EmptyState {
                Layout.fillWidth: true
                title: qsTr("No batch output")
                body: qsTr("No file has been generated. The current backend exposes no batch-job endpoint, so queued progress and output are never simulated.")
            }

            FormField {
                Layout.fillWidth: true
                enabled: false
                label: qsTr("Generation feedback (unavailable)")
                placeholder: qsTr("Feedback becomes available only after a supported batch-job contract exists.")
                value: root.feedback
                multiline: true
                controlHeight: 88
            }
        }
    }
}
