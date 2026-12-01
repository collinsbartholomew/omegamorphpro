pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Dialogs
import QtQuick.Layouts
import OmegaMorph

ScrollView {
    id: root

    property string family: "lucy"
    property bool uploadsEnabled: true
    property bool examplesEnabled: true

    readonly property string familyKey: {
        const value = root.family.toLowerCase()
        if (value.indexOf("restyle") >= 0)
            return "lucy-restyle"
        if (value.indexOf("vton") >= 0 || value.indexOf("try-on") >= 0)
            return "lucy-vton"
        return "lucy"
    }
    readonly property var examples: {
        if (root.familyKey === "lucy-restyle")
            return [
                { label: qsTr("Podcast microphone"), url: "qrc:/models/realtime/lucy-restyle/01-podcast-mic.mp4" },
                { label: qsTr("Home office webcam"), url: "qrc:/models/realtime/lucy-restyle/02-home-office-webcam.mp4" },
                { label: qsTr("Founder pitch"), url: "qrc:/models/realtime/lucy-restyle/03-founder-pitch.mp4" }
            ]
        if (root.familyKey === "lucy-vton")
            return [
                { label: qsTr("Model"), url: "qrc:/models/realtime/lucy-vton/01-model.mp4" },
                { label: qsTr("Lecturer"), url: "qrc:/models/realtime/lucy-vton/02-lecturer.mp4" },
                { label: qsTr("Home"), url: "qrc:/models/realtime/lucy-vton/03-home.mp4" }
            ]
        return [
            { label: qsTr("Warm white wall"), url: "qrc:/models/realtime/lucy/01-warm-white-wall.mp4" },
            { label: qsTr("Window shadow"), url: "qrc:/models/realtime/lucy/02-window-shadow.mp4" },
            { label: qsTr("Bare desk"), url: "qrc:/models/realtime/lucy/03-bare-desk.mp4" }
        ]
    }

    signal sourceSelected(string kind, url sourceUrl)
    signal cameraRequested(string deviceId)
    signal uploadSelected(url sourceUrl)
    signal exampleSelected(url sourceUrl)

    implicitWidth: 440
    implicitHeight: Math.min(480, contentLayout.implicitHeight + topPadding + bottomPadding)
    padding: Metrics.spacingLg
    clip: true
    contentWidth: availableWidth
    ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
    ScrollBar.vertical: StyledScrollBar {}
    background: Rectangle {
        color: Colors.background
        radius: Metrics.radiusBase
        border.color: Colors.border
        border.width: 1
    }

    Accessible.role: Accessible.Grouping
    Accessible.name: qsTr("Select video input")

    function cameraIndex() {
        if (Media.cameras === null || Media.cameras === undefined)
            return -1
        for (let index = 0; index < Media.cameras.length; ++index) {
            if (Media.cameras[index].id === Media.currentDeviceId)
                return index
        }
        return -1
    }

    function selectCamera(deviceId) {
        let selectedId = deviceId
        if (selectedId.length === 0 && Media.deviceCount > 0)
            selectedId = Media.deviceIdAt(0)
        if (selectedId.length === 0)
            return false
        const accepted = Media.startCamera(selectedId)
        if (accepted) {
            root.cameraRequested(selectedId)
            root.sourceSelected("camera", "")
        }
        return accepted
    }

    function selectUpload(sourceUrl) {
        const accepted = Media.selectUpload(sourceUrl)
        if (accepted) {
            root.uploadSelected(sourceUrl)
            root.sourceSelected("upload", sourceUrl)
        }
        return accepted
    }

    function selectExample(sourceUrl) {
        const accepted = Media.selectExample(sourceUrl)
        if (accepted) {
            root.exampleSelected(sourceUrl)
            root.sourceSelected("example", sourceUrl)
        }
        return accepted
    }

    Component.onCompleted: Media.refreshDevices()

    ColumnLayout {
        id: contentLayout
        width: root.availableWidth
        spacing: Metrics.spacingLg

        Text {
            Layout.fillWidth: true
            horizontalAlignment: Text.AlignHCenter
            text: qsTr("Select video input") + " <font color='" + Colors.accent + "'>*</font>"
            color: Colors.foreground
            font: Theme.fontBody
            textFormat: Text.RichText
            wrapMode: Text.WordWrap
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: Metrics.spacingSm

            Button {
                Layout.fillWidth: true
                Layout.minimumHeight: Platform.mobile ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
                text: qsTr("Open camera")
                font: Theme.fontBody
                enabled: Media.deviceCount > 0 && Media.permissionStatus !== "denied"
                Accessible.name: qsTr("Open camera")
                Accessible.description: Media.deviceCount === 0 ? qsTr("No camera is available") : Media.permissionStatus === "denied" ? qsTr("Camera permission was denied") : qsTr("Start the selected camera")
                onClicked: root.selectCamera(Media.currentDeviceId)
            }

            Button {
                Layout.fillWidth: true
                Layout.minimumHeight: Platform.mobile ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
                visible: root.uploadsEnabled
                text: qsTr("Upload video")
                font: Theme.fontBody
                Accessible.name: qsTr("Upload video")
                Accessible.description: qsTr("Choose an MP4, WebM, or MOV video up to 500 MiB")
                onClicked: uploadDialog.open()
            }
        }

        ComboBox {
            id: cameraCombo
            Layout.fillWidth: true
            Layout.minimumHeight: Platform.mobile ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
            visible: Media.deviceCount > 0
            model: Media.cameras
            textRole: "name"
            valueRole: "id"
            currentIndex: root.cameraIndex()
            displayText: Media.currentDeviceName.length > 0 ? Media.currentDeviceName : qsTr("Choose camera")
            font: Theme.fontSmall
            Accessible.name: qsTr("Camera device")
            Accessible.description: qsTr("Select which camera to open")
            onActivated: function(index) {
                const deviceId = cameraCombo.valueAt(index)
                if (deviceId !== undefined)
                    root.selectCamera(deviceId)
            }

            delegate: ItemDelegate {
                id: cameraDelegate

                required property int index

                width: cameraCombo.width
                implicitHeight: Platform.mobile ? Metrics.minimumTouchTarget : Metrics.controlHeight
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
        }

        Text {
            Layout.fillWidth: true
            visible: Media.permissionStatus === "denied"
            text: qsTr("Camera permission was denied")
            color: Colors.warning
            font: Theme.fontSmall
            wrapMode: Text.Wrap
            textFormat: Text.PlainText
        }

        ColumnLayout {
            Layout.fillWidth: true
            visible: root.examplesEnabled
            spacing: Metrics.spacingMd

            RowLayout {
                Layout.fillWidth: true
                spacing: Metrics.spacingMd

                Rectangle {
                    Layout.fillWidth: true
                    Layout.preferredHeight: Metrics.dividerHeight
                    color: Colors.border
                }
                Text {
                    text: qsTr("or start with asset")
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
                columns: root.availableWidth < Metrics.dialogWidthSmall ? 1 : 3
                columnSpacing: Metrics.spacingSm
                rowSpacing: Metrics.spacingSm

                Repeater {
                    model: root.examples
                    delegate: Button {
                        required property var modelData
                        Layout.fillWidth: true
                        Layout.minimumHeight: Metrics.minimumTouchTarget
                        Layout.preferredHeight: Metrics.controlHeightTouch
                        text: modelData.label
                        font: Theme.fontSmall
                        Accessible.name: qsTr("Use example: %1").arg(modelData.label)
                        onClicked: root.selectExample(modelData.url)
                    }
                }
            }
        }

        Text {
            Layout.fillWidth: true
            visible: Media.lastError.length > 0
            text: Media.lastError
            color: Colors.destructive
            font: Theme.fontSmall
            wrapMode: Text.Wrap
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
