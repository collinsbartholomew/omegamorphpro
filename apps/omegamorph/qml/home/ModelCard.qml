pragma ComponentBehavior: Bound
import OmegaMorph
import QtMultimedia
import QtQuick
import QtQuick.Controls as Controls
import QtQuick.Layouts

Controls.Button {
    id: root

    property string title: ""
    property string description: ""
    property url videoSource
    property url posterSource
    property url iconSource
    property url hoverIconSource
    property string route: ""
    property var badges: []
    property bool reducedMotion: false
    readonly property bool previewActive: !root.reducedMotion && (root.hovered || root.activeFocus || root.pressed)
    readonly property real mediaAspectRatio: 296.0 / 170.0

    implicitWidth: Metrics.contentWidthNarrow
    implicitHeight: cardColumn.implicitHeight + root.topPadding + root.bottomPadding
    leftPadding: Metrics.spacingSm
    rightPadding: Metrics.spacingSm
    topPadding: Metrics.spacingSm
    bottomPadding: Metrics.spacingMd
    focusPolicy: Qt.StrongFocus
    hoverEnabled: true

    Accessible.role: Accessible.Button
    Accessible.name: root.title + ". " + root.description
    Accessible.description: qsTr("OPEN THE %1 WORKSPACE").arg(root.title)
    Keys.onReturnPressed: function(event) {
        if (!event.isAutoRepeat && root.enabled)
            root.clicked();
        event.accepted = root.enabled;
    }
    Keys.onEnterPressed: function(event) {
        if (!event.isAutoRepeat && root.enabled)
            root.clicked();
        event.accepted = root.enabled;
    }

    function syncPreview() {
        if (root.visible && root.previewActive) {
            preview.play()
        } else {
            preview.pause()
            preview.position = 0
        }
    }

    onPreviewActiveChanged: root.syncPreview()
    onVisibleChanged: root.syncPreview()
    Component.onCompleted: root.syncPreview()

    background: Rectangle {
        radius: Metrics.radiusField
        color: root.down ? Colors.secondary : root.previewActive ? Colors.card : Colors.transparent
        border.width: root.visualFocus ? Metrics.focusRingWidth : Metrics.borderWidth
        border.color: root.visualFocus ? Colors.accent : Colors.border
    }

    contentItem: ColumnLayout {
        id: cardColumn

        spacing: Metrics.spacingMd

        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: width / root.mediaAspectRatio
            color: Colors.mutedSurface
            radius: Metrics.radiusMd
            border.width: Metrics.borderWidth
            border.color: Colors.hairline
            clip: true
            Accessible.ignored: true

            Image {
                anchors.fill: parent
                source: root.posterSource
                asynchronous: true
                fillMode: Image.PreserveAspectCrop
                sourceSize.width: Math.max(1, Math.round(width))
                sourceSize.height: Math.max(1, Math.round(height))
                Accessible.ignored: true
            }

            VideoOutput {
                id: cardVideoOutput

                anchors.fill: parent
                visible: root.previewActive && preview.mediaStatus !== MediaPlayer.InvalidMedia
                fillMode: VideoOutput.PreserveAspectCrop
                Accessible.ignored: true
            }

            MediaPlayer {
                id: preview

                source: root.videoSource
                autoPlay: false
                loops: MediaPlayer.Infinite
                videoOutput: cardVideoOutput
                audioOutput: AudioOutput {
                    muted: true
                }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            Layout.leftMargin: Metrics.spacingSm
            Layout.rightMargin: Metrics.spacingSm
            spacing: Metrics.spacingMd

            ColumnLayout {
                Layout.fillWidth: true
                spacing: Metrics.spacingSm

                Text {
                    Layout.fillWidth: true
                    text: root.title
                    color: Colors.foreground
                    font.family: Theme.fontBodyLarge.family
                    font.pixelSize: Theme.fontBodyLarge.pixelSize
                    font.weight: Theme.fontWeightMedium
                    font.letterSpacing: Theme.trackingWide
                    elide: Text.ElideRight
                    textFormat: Text.PlainText
                    Accessible.ignored: true
                }

                Text {
                    Layout.fillWidth: true
                    text: root.description
                    color: Colors.mutedForeground
                    font.family: Theme.fontBody.family
                    font.pixelSize: Theme.fontBody.pixelSize
                    font.weight: Theme.fontWeightMedium
                    elide: Text.ElideRight
                    textFormat: Text.PlainText
                    Accessible.ignored: true
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Metrics.spacingXs

                    Repeater {
                        model: root.badges

                        Badge {
                            required property var modelData

                            text: String(modelData)
                            variant: "outline"
                            maxWidth: Metrics.contentWidthNarrow / 2
                            Accessible.ignored: true
                        }
                    }

                    Text {
                        id: cardCta

                        Layout.fillWidth: true
                        Layout.alignment: Qt.AlignVCenter
                        horizontalAlignment: root.badges.length === 0 ? Text.AlignLeft : Text.AlignRight
                        text: qsTr("OPEN WORKSPACE →")
                        color: root.previewActive ? Colors.foreground : Colors.mutedForeground
                        font.family: Theme.fontCaption.family
                        font.pixelSize: Theme.fontCaption.pixelSize
                        font.weight: Theme.fontCaption.weight
                        font.letterSpacing: Theme.fontCaption.letterSpacing
                        elide: Text.ElideRight
                        maximumLineCount: 1
                        textFormat: Text.PlainText
                        Accessible.ignored: true
                    }
                }
            }

            Image {
                Layout.preferredWidth: Metrics.controlHeight + Metrics.spacingXs
                Layout.preferredHeight: Metrics.controlHeight + Metrics.spacingXs
                Layout.alignment: Qt.AlignVCenter
                source: root.previewActive ? root.hoverIconSource : root.iconSource
                asynchronous: true
                fillMode: Image.PreserveAspectFit
                sourceSize.width: Metrics.controlHeight + Metrics.spacingXs
                sourceSize.height: Metrics.controlHeight + Metrics.spacingXs
                Accessible.ignored: true
            }
        }
    }
}
