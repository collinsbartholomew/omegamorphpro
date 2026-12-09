pragma ComponentBehavior: Bound
import OmegaMorph
import QtMultimedia
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Item {
    id: root

    property string modelFamily: ""
    property var family: null
    property var familyRegistry: null
    property var modelVersion: null
    property var selectedVersion: null
    property string generationSurface: "realtime"
    property string headline: ""
    property string description: ""
    property var aboutClips: []
    property bool loading: false
    property string error: ""

    readonly property bool compact: width < Metrics.mobileBreakpoint
    readonly property var effectiveFamily: root.family !== null && root.family !== undefined
        ? root.family
        : (root.familyRegistry !== null && root.familyRegistry !== undefined
           && typeof root.familyRegistry === "object"
           && root.familyRegistry.length === undefined ? root.familyRegistry : null)
    readonly property string effectiveHeadline: root.headline.length > 0 ? root.headline
                                               : root.effectiveFamily !== null
                                                 ? text(root.effectiveFamily.aboutHeadline, text(root.effectiveFamily.title, "")) : ""
    readonly property string effectiveTagline: root.effectiveFamily !== null
        ? text(root.effectiveFamily.realtimeDescription, text(root.effectiveFamily.description, "")) : ""
    readonly property string effectiveDescription: root.description.length > 0 ? root.description
                                                  : root.effectiveFamily !== null
                                                    ? text(root.effectiveFamily.aboutDescription, "") : ""
    readonly property var clips: root.list(root.aboutClips).length > 0 ? root.list(root.aboutClips)
        : (root.effectiveFamily !== null ? root.list(root.effectiveFamily.aboutClips) : [])
    readonly property int clipCount: root.clips.length
    readonly property var pricingRows: root.effectiveFamily !== null
        ? root.list(root.effectiveFamily.pricing) : []
    readonly property string pricingDescription: root.effectiveFamily !== null
        ? text(root.effectiveFamily.pricingDescription, qsTr("Video models are charged per second of generated video. Final cost depends on video duration and selected resolution.")) : ""
    readonly property string fastModeDescription: root.effectiveFamily !== null
        ? text(root.effectiveFamily.fastModeDescription, "") : ""
    readonly property var versionForPricing: root.modelVersion !== null && root.modelVersion !== undefined
        ? root.modelVersion
        : (root.selectedVersion !== null && root.selectedVersion !== undefined ? root.selectedVersion : null)
    readonly property bool loadingVisible: root.loading
    readonly property bool errorVisible: !root.loading && root.error.length > 0
    readonly property bool contentVisible: !root.loading && root.error.length === 0

    Accessible.role: Accessible.Grouping
    Accessible.name: qsTr("About %1").arg(root.effectiveHeadline.length > 0 ? root.effectiveHeadline : root.modelFamily)

    function text(value, fallback) {
        return value === undefined || value === null || value === "" ? fallback : String(value)
    }

    function list(value) {
        return value !== null && value !== undefined && typeof value === "object"
                && typeof value.length === "number" ? value : []
    }

    BusyIndicator {
        anchors.centerIn: parent
        visible: root.loadingVisible
        running: root.loading
        size: Metrics.spacing2xl
        text: qsTr("Loading model details")
    }

    ErrorState {
        anchors.centerIn: parent
        visible: root.errorVisible
        width: Math.min(480, Math.max(0, root.width - 2 * Metrics.spacingXl))
        title: qsTr("Model details unavailable")
        message: root.error
        showRetry: false
    }

    Flickable {
        id: scroll

        anchors.fill: parent
        visible: root.contentVisible
        clip: true
        contentWidth: width
        contentHeight: contentColumn.height + 2 * Metrics.spacingXl
        flickableDirection: Flickable.VerticalFlick
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height

        ScrollBar.vertical: StyledScrollBar {
            thin: true
            accessibleName: qsTr("About section scroll bar")
        }

        ColumnLayout {
            id: contentColumn

            x: Metrics.spacingLg
            y: Metrics.spacingXl
            width: Math.max(0, scroll.width - 2 * Metrics.spacingLg)
            spacing: Metrics.spacingXl

            GridLayout {
                Layout.fillWidth: true
                columns: root.compact ? 1 : 2
                columnSpacing: Metrics.spacingXl
                rowSpacing: Metrics.spacingXl

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: Metrics.spacingMd

                    Text {
                        Layout.fillWidth: true
                        text: root.effectiveHeadline.length > 0 ? root.effectiveHeadline : qsTr("About")
                        font: Theme.fontTitle
                        color: Colors.foreground
                        wrapMode: Text.Wrap
                        textFormat: Text.PlainText

                        Accessible.role: Accessible.Heading
                        Accessible.name: text
                    }

                    Text {
                        Layout.fillWidth: true
                        visible: root.effectiveTagline.length > 0
                        text: root.effectiveTagline
                        color: Colors.mutedForeground
                        font: Theme.fontBodyLarge
                        wrapMode: Text.Wrap
                        textFormat: Text.PlainText
                    }

                    Text {
                        Layout.fillWidth: true
                        visible: root.effectiveDescription.length > 0
                        text: root.effectiveDescription
                        color: Colors.mutedForeground
                        font: Theme.fontBody
                        lineHeight: Theme.leadingNormal
                        wrapMode: Text.Wrap
                        textFormat: Text.PlainText
                    }
                }

                ModelPricingTable {
                    Layout.fillWidth: true
                    Layout.maximumWidth: Metrics.contentWidthNarrow
                    modelVersion: root.versionForPricing
                    pricing: root.pricingRows
                    description: root.pricingDescription
                    fastModeDescription: root.fastModeDescription
                }
            }

            SectionHeader {
                Layout.fillWidth: true
                visible: root.clipCount > 0
                title: qsTr("Examples")
            }

            EmptyState {
                Layout.fillWidth: true
                visible: root.clipCount === 0
                framed: false
                title: qsTr("No examples available")
                body: qsTr("This model has no local example clips.")
            }

            Flow {
                Layout.fillWidth: true
                visible: root.clipCount > 0
                spacing: Metrics.spacingLg

                Repeater {
                    model: root.clips

                    Rectangle {
                        id: clipCard

                        required property var modelData
                        required property int index
                        readonly property url clipSource: String(modelData)
                        readonly property bool available: clipVideo.mediaStatus !== MediaPlayer.InvalidMedia
                                                       && clipVideo.error === MediaPlayer.NoError

                        width: Math.min(Metrics.clipPreviewWidth, Math.max(0, contentColumn.width))
                        height: Metrics.clipPreviewHeight
                        color: Colors.background
                        border.color: Colors.border
                        border.width: Metrics.borderWidth
                        radius: Metrics.radiusBase
                        clip: true
                        focusPolicy: Qt.StrongFocus

                        Accessible.role: Accessible.Button
                        Accessible.name: !clipCard.available
                            ? qsTr("Example clip %1 unavailable").arg(index + 1)
                            : clipVideo.playbackState === MediaPlayer.PlayingState
                              ? qsTr("Pause example clip %1").arg(index + 1)
                              : qsTr("Play example clip %1").arg(index + 1)

                        function togglePlayback() {
                            if (!clipCard.available)
                                return
                            if (clipVideo.playbackState === MediaPlayer.PlayingState)
                                clipVideo.pause()
                            else
                                clipVideo.play()
                        }

                        Keys.onSpacePressed: function(event) {
                            if (clipCard.available) {
                                clipCard.togglePlayback()
                                event.accepted = true
                            } else {
                                event.accepted = false
                            }
                        }
                        Keys.onReturnPressed: function(event) {
                            if (clipCard.available) {
                                clipCard.togglePlayback()
                                event.accepted = true
                            } else {
                                event.accepted = false
                            }
                        }
                        Keys.onEnterPressed: function(event) {
                            if (clipCard.available) {
                                clipCard.togglePlayback()
                                event.accepted = true
                            } else {
                                event.accepted = false
                            }
                        }

                        VideoOutput {
                            id: clipVideoOutput

                            anchors.fill: parent
                            fillMode: VideoOutput.PreserveAspectCrop
                        }

                        MediaPlayer {
                            id: clipVideo

                            source: clipCard.clipSource
                            autoPlay: false
                            loops: MediaPlayer.Infinite
                            videoOutput: clipVideoOutput

                            audioOutput: AudioOutput {
                                muted: true
                            }
                        }

                        MouseArea {
                            anchors.fill: parent
                            enabled: clipCard.available
                            hoverEnabled: true
                            Accessible.ignored: true
                            onEntered: clipVideo.play()
                            onExited: {
                                clipVideo.pause()
                                clipVideo.position = 0
                            }
                            onClicked: clipCard.togglePlayback()
                        }

                        Rectangle {
                            anchors.centerIn: parent
                            visible: clipCard.available && clipVideo.playbackState !== MediaPlayer.PlayingState
                            width: Metrics.desktopTargetMin + Metrics.spacingSm
                            height: width
                            radius: Metrics.radiusFull
                            color: Colors.whiteSubtleMuted

                            Icon {
                                anchors.centerIn: parent
                                name: "play"
                                size: Metrics.iconMd
                                color: Colors.foreground
                                Accessible.ignored: true
                            }
                        }

                        Rectangle {
                            anchors.fill: parent
                            visible: !clipCard.available
                            color: Colors.blackStrongMuted

                            ColumnLayout {
                                anchors.centerIn: parent
                                spacing: Metrics.spacingSm

                                Icon {
                                    Layout.alignment: Qt.AlignHCenter
                                    name: "warning"
                                    size: Metrics.iconMd
                                    color: Colors.destructive
                                    Accessible.ignored: true
                                }

                                Text {
                                    Layout.alignment: Qt.AlignHCenter
                                    text: qsTr("Clip unavailable")
                                    color: Colors.foreground
                                    font: Theme.fontSmall
                                    wrapMode: Text.Wrap
                                    horizontalAlignment: Text.AlignHCenter
                                    textFormat: Text.PlainText
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}