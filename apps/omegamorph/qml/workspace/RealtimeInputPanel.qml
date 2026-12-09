pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Controls
import QtQuick.Dialogs
import QtQuick.Layouts

ScrollView {
    id: root

    objectName: "realtimeInputPanel"

    readonly property bool compact: width < Metrics.contentWidthNarrow
    readonly property bool permissionDenied: Media.permissionStatus === "denied" || Media.microphonePermissionStatus === "denied"
    readonly property bool permissionUndetermined: !root.permissionDenied
            && (Media.permissionStatus === "undetermined" || Media.microphonePermissionStatus === "undetermined")

    property string modelFamily: "lucy"
    property var examples: []
    property bool canClose: true

    signal sourceSelected(string kind, url sourceUrl)
    signal closeRequested()

    function cameraIndex() {
        if (Media.cameras === undefined || Media.cameras === null)
            return -1
        for (let index = 0; index < Media.cameras.length; ++index) {
            const camera = Media.cameras[index]
            if (camera !== null && camera !== undefined && String(camera.id) === String(Media.currentDeviceId))
                return index
        }
        return -1
    }

    function exampleUrl(value) {
        if (value === null || value === undefined)
            return ""
        if (typeof value !== "object")
            return String(value)
        const names = ["url", "source", "src", "video", "path"]
        for (let index = 0; index < names.length; ++index) {
            if (value[names[index]] !== undefined && value[names[index]] !== null)
                return String(value[names[index]])
        }
        return ""
    }

    function exampleLabel(value, index) {
        if (value !== null && value !== undefined && typeof value === "object") {
            const names = ["label", "name", "title"]
            for (let field = 0; field < names.length; ++field) {
                if (value[names[field]] !== undefined && value[names[field]] !== null && String(value[names[field]]).length > 0)
                    return String(value[names[field]])
            }
        }
        return qsTr("Example %1").arg(index + 1)
    }

    function selectCamera(deviceId) {
        let selectedId = String(deviceId === undefined || deviceId === null ? "" : deviceId)
        if (selectedId.length === 0 && Media.deviceCount > 0)
            selectedId = String(Media.deviceIdAt(0))
        if (selectedId.length === 0)
            return false
        const accepted = Media.startCamera(selectedId)
        if (accepted)
            root.sourceSelected("camera", "")
        return accepted
    }

    function selectUpload(sourceUrl) {
        const accepted = Media.selectUpload(sourceUrl)
        if (accepted)
            root.sourceSelected("upload", sourceUrl)
        return accepted
    }

    function selectExample(sourceUrl) {
        const accepted = Media.selectExample(sourceUrl)
        if (accepted)
            root.sourceSelected("example", sourceUrl)
        return accepted
    }

    implicitWidth: Metrics.contentWidthNarrow
    implicitHeight: Math.min(Metrics.windowMinHeight - Metrics.headerHeight, contentLayout.implicitHeight + topPadding + bottomPadding)
    padding: Metrics.spacingLg
    clip: true
    contentWidth: availableWidth

    background: Rectangle {
        color: Colors.card
        radius: Metrics.radiusBase
        border.color: Colors.borderStrong
        border.width: Metrics.borderWidth
    }

    Accessible.role: Accessible.Grouping
    Accessible.name: qsTr("Select video input")

    Component.onCompleted: Media.refreshDevices()

    ColumnLayout {
        id: contentLayout

        width: root.availableWidth
        spacing: Metrics.spacingLg

        RowLayout {
            Layout.fillWidth: true
            spacing: Metrics.spacingMd

            ColumnLayout {
                Layout.fillWidth: true
                spacing: Metrics.spacing2xs

                Text {
                    Layout.fillWidth: true
                    text: qsTr("Select video input")
                    color: Colors.foreground
                    font: Theme.fontTitle
                    wrapMode: Text.WordWrap
                    textFormat: Text.PlainText
                    Accessible.role: Accessible.Heading
                    Accessible.name: text
                }

                Text {
                    Layout.fillWidth: true
                    text: qsTr("Use a camera, a local video, or one of the bundled examples.")
                    color: Colors.mutedForeground
                    font: Theme.fontSmall
                    wrapMode: Text.WordWrap
                    textFormat: Text.PlainText
                    Accessible.ignored: true
                }
            }

            IconButton {
                visible: root.canClose
                Layout.minimumWidth: root.compact ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
                Layout.minimumHeight: root.compact ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
                iconText: "×"
                accessibleName: qsTr("Close input selection")
                accessibleDescription: qsTr("Return to the realtime stage")
                onClicked: root.closeRequested()
            }
        }

        GridLayout {
            Layout.fillWidth: true
            columns: root.compact ? 1 : 2
            columnSpacing: Metrics.spacingSm
            rowSpacing: Metrics.spacingSm

            PrimaryButton {
                objectName: "openCameraButton"
                Layout.fillWidth: true
                Layout.minimumHeight: Metrics.minimumTouchTarget
                text: qsTr("Open camera")
                enabled: Media.deviceCount > 0
                accessibleDescription: Media.deviceCount === 0 ? qsTr("No camera is available") : root.permissionDenied ? qsTr("Recheck camera and microphone access after changing system settings") : qsTr("Start the selected camera")
                onClicked: root.selectCamera(Media.currentDeviceId)
            }

            SecondaryButton {
                Layout.fillWidth: true
                Layout.minimumHeight: Metrics.minimumTouchTarget
                text: qsTr("Upload video")
                accessibleDescription: qsTr("Choose an MP4, WebM, or MOV video up to 500 MiB")
                onClicked: uploadDialog.open()
            }
        }

        ComboBox {
            id: cameraCombo

            Layout.fillWidth: true
            Layout.preferredHeight: Metrics.inputHeight
            Layout.minimumHeight: Metrics.minimumTouchTarget
            visible: Media.deviceCount > 0
            model: Media.cameras
            textRole: "name"
            valueRole: "id"
            currentIndex: root.cameraIndex()
            displayText: Media.currentDeviceName.length > 0 ? Media.currentDeviceName : qsTr("Choose camera")
            font: Theme.fontSmall
            Accessible.role: Accessible.ComboBox
            Accessible.name: qsTr("Camera device")
            Accessible.description: qsTr("Select which camera to open. Use the up and down arrow keys to change the selection.")
            onActivated: function(index) {
                const deviceId = cameraCombo.valueAt(index)
                if (deviceId !== undefined)
                    root.selectCamera(deviceId)
            }

            delegate: ItemDelegate {
                id: cameraDelegate

                required property int index

                width: cameraCombo.width
                implicitHeight: root.compact || Platform.mobile ? Metrics.minimumTouchTarget : Metrics.controlHeight
                text: cameraCombo.textAt(index)
                highlighted: cameraCombo.highlightedIndex === index
                font: Theme.fontSmall

                contentItem: Text {
                    text: cameraDelegate.text
                    color: Colors.foreground
                    font: cameraDelegate.font
                    verticalAlignment: Text.AlignVCenter
                    elide: Text.ElideRight
                    textFormat: Text.PlainText
                }
            }

            contentItem: Text {
                leftPadding: Metrics.fieldPaddingHorizontal
                rightPadding: cameraCombo.indicator.width + Metrics.spacingMd
                text: cameraCombo.displayText
                color: Colors.foreground
                font: cameraCombo.font
                verticalAlignment: Text.AlignVCenter
                elide: Text.ElideRight
                textFormat: Text.PlainText
            }

            background: Rectangle {
                color: Colors.inputBackground
                radius: Metrics.radiusField
                border.color: cameraCombo.activeFocus ? Colors.ring : Colors.inputBorder
                border.width: cameraCombo.activeFocus ? Metrics.focusRingWidth : Metrics.borderWidth
            }
        }

        Text {
            Layout.fillWidth: true
            visible: root.permissionDenied
            text: qsTr("Camera or microphone access is denied. Allow access in system settings, then retry. You can still upload a video or choose an example.")
            color: Colors.warning
            font: Theme.fontSmall
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
        }

        Text {
            Layout.fillWidth: true
            visible: root.permissionUndetermined
            text: qsTr("Camera and microphone access has not been decided yet. Grant access to use your camera, or upload a video instead.")
            color: Colors.warning
            font: Theme.fontSmall
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
        }

        Flow {
            Layout.fillWidth: true
            visible: root.permissionUndetermined
            spacing: Metrics.spacingSm

            SecondaryButton {
                objectName: "requestPermissionsButton"
                Layout.minimumHeight: Metrics.minimumTouchTarget
                text: qsTr("Request access")
                accessibleDescription: qsTr("Ask the system for camera and microphone access, then open the selected camera")
                onClicked: {
                    if (typeof Media.requestCameraPermission === "function")
                        Media.requestCameraPermission()
                    if (typeof Media.requestMicrophonePermission === "function")
                        Media.requestMicrophonePermission()
                    if (!root.selectCamera(Media.currentDeviceId) && Media.lastError.length > 0)
                        App.notify(Media.lastError, "error")
                }
            }
        }

        Flow {
            Layout.fillWidth: true
            visible: root.permissionDenied
            spacing: Metrics.spacingSm

            SecondaryButton {
                objectName: "retryPermissionsButton"
                Layout.minimumHeight: Metrics.minimumTouchTarget
                text: qsTr("Retry permissions")
                accessibleDescription: qsTr("Recheck camera and microphone access and open the selected camera if access is now granted")
                onClicked: {
                    if (!root.selectCamera(Media.currentDeviceId) && Media.lastError.length > 0)
                        App.notify(Media.lastError, "error")
                }
            }

            SecondaryButton {
                objectName: "openPermissionSettingsButton"
                Layout.minimumHeight: Metrics.minimumTouchTarget
                text: qsTr("Open settings")
                accessibleDescription: qsTr("Open system settings to allow camera and microphone access")
                onClicked: {
                    if (!Media.openPermissionSettings() && Media.lastError.length > 0)
                        App.notify(Media.lastError, "error")
                }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            visible: root.examples !== null && root.examples !== undefined && root.examples.length > 0
            spacing: Metrics.spacingMd

            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: Metrics.dividerHeight
                color: Colors.border
            }

            Text {
                text: qsTr("Bundled examples")
                color: Colors.mutedForeground
                font: Theme.fontSmall
            }

            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: Metrics.dividerHeight
                color: Colors.border
            }
        }

        GridLayout {
            Layout.fillWidth: true
            visible: root.examples !== null && root.examples !== undefined && root.examples.length > 0
            columns: root.width < Metrics.contentWidthNarrow ? 1 : Math.min(3, root.examples.length)
            columnSpacing: Metrics.spacingSm
            rowSpacing: Metrics.spacingSm

            Repeater {
                model: root.examples

                delegate: SecondaryButton {
                    required property var modelData
                    required property int index

                    Layout.fillWidth: true
                    Layout.minimumHeight: Metrics.controlHeightTouch
                    text: root.exampleLabel(modelData, index)
                    enabled: root.exampleUrl(modelData).length > 0
                    accessibleName: qsTr("Use example: %1").arg(root.exampleLabel(modelData, index))
                    accessibleDescription: enabled ? qsTr("Load this bundled video as realtime input") : qsTr("This example has no local video source")
                    onClicked: root.selectExample(root.exampleUrl(modelData))
                }
            }
        }

        Text {
            Layout.fillWidth: true
            visible: Media.lastError.length > 0
            text: Media.lastError
            color: Colors.destructive
            font: Theme.fontSmall
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            Accessible.role: Accessible.AlertMessage
            Accessible.name: qsTr("Input error: %1").arg(Media.lastError)
        }
    }

    FileDialog {
        id: uploadDialog

        title: qsTr("Choose a video")
        fileMode: FileDialog.OpenFile
        nameFilters: [qsTr("Video files (*.mp4 *.webm *.mov)")]
        onAccepted: root.selectUpload(selectedFile)
    }
}
