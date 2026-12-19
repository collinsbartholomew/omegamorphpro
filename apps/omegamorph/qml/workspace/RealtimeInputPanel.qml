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
        return qsTr("EXAMPLE %1").arg(index + 1)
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
    Accessible.name: qsTr("SELECT VIDEO INPUT")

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
                    text: qsTr("SELECT VIDEO INPUT")
                    color: Colors.foreground
                    font: Theme.fontTitle
                    wrapMode: Text.WordWrap
                    textFormat: Text.PlainText
                    Accessible.role: Accessible.Heading
                    Accessible.name: text
                }

                Text {
                    Layout.fillWidth: true
                    text: qsTr("PRESS PLAY TO START WITH CAMERA")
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
                accessibleName: qsTr("CLOSE INPUT SELECTION")
                accessibleDescription: qsTr("RETURN TO THE REALTIME STAGE")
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
                text: qsTr("START CAMERA STREAMING")
                enabled: Media.deviceCount > 0
                accessibleDescription: Media.deviceCount === 0 ? qsTr("NO CAMERA IS AVAILABLE") : root.permissionDenied ? qsTr("RECHECK CAMERA AND MICROPHONE ACCESS AFTER CHANGING SYSTEM SETTINGS") : qsTr("START THE SELECTED CAMERA")
                onClicked: root.selectCamera(Media.currentDeviceId)
            }

            SecondaryButton {
                Layout.fillWidth: true
                Layout.minimumHeight: Metrics.minimumTouchTarget
                text: App.authenticated === false ? qsTr("SIGN IN TO UPLOAD VIDEO") : qsTr("UPLOAD VIDEO")
                accessibleDescription: App.authenticated === false ? qsTr("SIGN IN BEFORE UPLOADING A VIDEO") : qsTr("CHOOSE AN MP4, WEBM, OR MOV VIDEO UP TO 500 MIB")
                onClicked: {
                    if (App.authenticated === false) {
                        if (typeof App.openAuth === "function")
                            App.openAuth()
                        return
                    }
                    uploadDialog.open()
                }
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
            displayText: Media.currentDeviceName.length > 0 ? Media.currentDeviceName : qsTr("CHOOSE CAMERA")
            font: Theme.fontSmall
            Accessible.role: Accessible.ComboBox
            Accessible.name: qsTr("CAMERA DEVICE")
            Accessible.description: qsTr("SELECT WHICH CAMERA TO OPEN. USE THE UP AND DOWN ARROW KEYS TO CHANGE THE SELECTION.")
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
            text: qsTr("CAMERA OR MICROPHONE ACCESS IS DENIED. ALLOW ACCESS IN SYSTEM SETTINGS, THEN RETRY. YOU CAN STILL UPLOAD A VIDEO OR CHOOSE AN EXAMPLE.")
            color: Colors.warning
            font: Theme.fontSmall
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
        }

        Text {
            Layout.fillWidth: true
            visible: root.permissionUndetermined
            text: qsTr("CAMERA AND MICROPHONE ACCESS HAS NOT BEEN DECIDED YET. GRANT ACCESS TO USE YOUR CAMERA, OR UPLOAD A VIDEO INSTEAD.")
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
                text: qsTr("REQUEST ACCESS")
                accessibleDescription: qsTr("ASK THE SYSTEM FOR CAMERA AND MICROPHONE ACCESS, THEN OPEN THE SELECTED CAMERA")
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
                text: qsTr("RETRY PERMISSIONS")
                accessibleDescription: qsTr("RECHECK CAMERA AND MICROPHONE ACCESS AND OPEN THE SELECTED CAMERA IF ACCESS IS NOW GRANTED")
                onClicked: {
                    if (!root.selectCamera(Media.currentDeviceId) && Media.lastError.length > 0)
                        App.notify(Media.lastError, "error")
                }
            }

            SecondaryButton {
                objectName: "openPermissionSettingsButton"
                Layout.minimumHeight: Metrics.minimumTouchTarget
                text: qsTr("OPEN SETTINGS")
                accessibleDescription: qsTr("OPEN SYSTEM SETTINGS TO ALLOW CAMERA AND MICROPHONE ACCESS")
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
                text: qsTr("BUNDLED EXAMPLES")
                color: Colors.mutedForeground
                font: Theme.fontSmall
                textFormat: Text.PlainText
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
                    accessibleName: qsTr("USE EXAMPLE: %1").arg(root.exampleLabel(modelData, index))
                    accessibleDescription: enabled ? qsTr("LOAD THIS BUNDLED VIDEO AS REALTIME INPUT") : qsTr("THIS EXAMPLE HAS NO LOCAL VIDEO SOURCE")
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
            Accessible.name: qsTr("INPUT ERROR: %1").arg(Media.lastError)
        }
    }

    FileDialog {
        id: uploadDialog

        title: qsTr("CHOOSE A VIDEO")
        fileMode: FileDialog.OpenFile
        nameFilters: [qsTr("VIDEO FILES (*.MP4 *.WEBM *.MOV)")]
        onAccepted: root.selectUpload(selectedFile)
    }
}
