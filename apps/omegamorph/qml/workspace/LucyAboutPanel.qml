pragma ComponentBehavior: Bound
import OmegaMorph
import QtMultimedia
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Item {
    id: root

    property string modelFamily: "lucy"
    property var family: root.registry
    property string generationSurface: "realtime"
    property string headline: ""
    property string shortDescription: ""
    property string description: ""
    property var aboutClips: []
    property var pricing: []
    property string pricingDescription: ""
    property string fastModeDescription: ""
    property bool loading: false
    property string error: ""

    readonly property var registry: content.registry
    readonly property bool compact: width < Metrics.tabletBreakpoint
    readonly property bool touchLayout: width < Metrics.mobileBreakpoint
    readonly property int pageMargin: touchLayout ? Metrics.pagePaddingMobile : Metrics.pagePadding
    readonly property string effectiveHeadline: root.headline.length > 0 ? root.headline : root.familyText("aboutHeadline", root.familyText("title", ""))
    readonly property string effectiveShortDescription: root.shortDescription.length > 0 ? root.shortDescription
                                                       : root.generationSurface === "batch"
                                                         ? root.familyText("batchDescription", "") : root.familyText("realtimeDescription", "")
    readonly property string effectiveDescription: root.description.length > 0 ? root.description
                                                  : root.generationSurface === "batch"
                                                    ? root.familyText("batchAboutDescription", root.familyText("aboutDescription", ""))
                                                    : root.familyText("aboutDescription", "")
    readonly property var clips: root.aboutClips !== null && root.aboutClips !== undefined && root.aboutClips.length !== undefined
                                && root.aboutClips.length > 0 ? root.aboutClips : root.familyClips()
    readonly property int clipCount: root.clips.length
    readonly property var pricingRows: root.pricing !== null && root.pricing !== undefined && root.pricing.length !== undefined
                                      && root.pricing.length > 0 ? root.pricing : root.familyList("pricing")
    readonly property string effectivePricingDescription: root.pricingDescription.length > 0
                                                          ? root.pricingDescription : root.familyText("pricingDescription", "")
    readonly property string effectiveFastModeDescription: root.fastModeDescription.length > 0
                                                           ? root.fastModeDescription : root.familyText("fastModeDescription", "")
    readonly property bool loadingVisible: root.loading
    readonly property bool errorVisible: !root.loading && root.error.length > 0
    readonly property bool contentVisible: !root.loading && root.error.length === 0

    Accessible.role: Accessible.Grouping
    Accessible.name: qsTr("About %1").arg(root.effectiveHeadline.length > 0 ? root.effectiveHeadline : root.modelFamily)

    function familyText(name, fallback) {
        if (root.family === null || root.family === undefined)
            return fallback
        const value = root.family[name]
        return value === undefined || value === null || value === "" ? fallback : String(value)
    }

    function familyList(name) {
        if (root.family === null || root.family === undefined)
            return []
        const value = root.family[name]
        return value !== null && value !== undefined && typeof value === "object" && value.length !== undefined ? value : []
    }

    function familyClips() {
        if (root.family === null || root.family === undefined || root.family.media === null || root.family.media === undefined)
            return root.familyList("aboutClips")
        const clips = root.family.media.aboutClips
        return clips !== null && clips !== undefined && clips.length !== undefined ? clips : []
    }

    function rateText(value) {
        const rate = Number(value)
        return isFinite(rate) ? rate.toLocaleString(Qt.locale(), "f", rate % 1 === 0 ? 0 : 2) : "0"
    }

    LucyRegistry {
        id: content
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
        width: Math.min(Metrics.dialogWidth, Math.max(0, root.width - 2 * Metrics.spacingXl))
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
        contentHeight: contentColumn.implicitHeight + 2 * root.pageMargin
        flickableDirection: Flickable.VerticalFlick
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height

        ScrollBar.vertical: StyledScrollBar {
            thin: true
            accessibleName: qsTr("About section scroll bar")
        }

        ColumnLayout {
            id: contentColumn

            x: root.pageMargin
            y: root.pageMargin
            width: Math.max(0, scroll.width - 2 * root.pageMargin)
            spacing: Metrics.spacingXl

            GridLayout {
                Layout.fillWidth: true
                columns: root.compact ? 1 : 2
                columnSpacing: Metrics.spacing2xl
                rowSpacing: Metrics.spacingXl

                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.maximumWidth: root.compact ? Number.POSITIVE_INFINITY : Metrics.dialogWidthLarge
                    spacing: Metrics.spacingMd

                    SectionHeader {
                        Layout.fillWidth: true
                        title: root.effectiveHeadline.length > 0 ? root.effectiveHeadline : qsTr("About")
                    }

                    Text {
                        Layout.fillWidth: true
                        visible: root.effectiveShortDescription.length > 0
                        text: root.effectiveShortDescription
                        color: Colors.mutedForeground
                        font: Theme.fontBody
                        lineHeight: Theme.leadingNormal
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

                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.preferredWidth: root.compact ? -1 : Metrics.contentWidthNarrow
                    spacing: Metrics.spacingMd

                    SectionHeader {
                        Layout.fillWidth: true
                        title: qsTr("Pricing")
                    }

                    EmptyState {
                        Layout.fillWidth: true
                        visible: root.pricingRows.length === 0
                        framed: false
                        title: qsTr("Pricing unavailable")
                        body: qsTr("No credit rates are published for this model version.")
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        visible: root.pricingRows.length > 0
                        spacing: Metrics.spacingNone

                        Repeater {
                            model: root.pricingRows

                            Rectangle {
                                id: pricingCard

                                required property var modelData
                                required property int index

                                Layout.fillWidth: true
                                implicitHeight: pricingRow.implicitHeight + 2 * Metrics.spacingMd
                                color: Colors.background
                                border.color: Colors.border
                                border.width: Metrics.borderWidth
                                radius: index === 0 ? Metrics.radiusMd : Metrics.radiusNone

                                RowLayout {
                                    id: pricingRow

                                    anchors.fill: parent
                                    anchors.margins: Metrics.spacingMd
                                    spacing: Metrics.spacingLg

                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        Layout.minimumWidth: 0
                                        spacing: Metrics.spacing2xs

                                        Text {
                                            Layout.fillWidth: true
                                            text: qsTr("Mode")
                                            color: Colors.mutedForeground
                                            font: Theme.fontBodyLarge
                                            elide: Text.ElideRight
                                            textFormat: Text.PlainText
                                        }

                                        Text {
                                            Layout.fillWidth: true
                                            text: String(pricingCard.modelData.mode)
                                            color: Colors.foreground
                                            font: Theme.fontBodyLarge
                                            wrapMode: Text.Wrap
                                            textFormat: Text.PlainText
                                        }
                                    }

                                    Rectangle {
                                        Layout.preferredWidth: Metrics.dividerHeight
                                        Layout.preferredHeight: Metrics.controlHeight
                                        color: Colors.border
                                    }

                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        Layout.minimumWidth: 0
                                        spacing: Metrics.spacing2xs

                                        Text {
                                            Layout.fillWidth: true
                                            text: String(pricingCard.modelData.resolution)
                                            color: Colors.mutedForeground
                                            font: Theme.fontBodyLarge
                                            elide: Text.ElideRight
                                            textFormat: Text.PlainText
                                        }

                                        Text {
                                            Layout.fillWidth: true
                                            text: root.rateText(pricingCard.modelData.credits) + " " + qsTr("Credits")
                                            color: Colors.foreground
                                            font: Theme.fontBodyLarge
                                            elide: Text.ElideRight
                                            textFormat: Text.PlainText
                                        }

                                        Text {
                                            Layout.fillWidth: true
                                            text: String(pricingCard.modelData.unit)
                                            color: Colors.mutedForeground
                                            font: Theme.fontSmall
                                            elide: Text.ElideRight
                                            textFormat: Text.PlainText
                                        }
                                    }
                                }
                            }
                        }

                        Rectangle {
                            Layout.fillWidth: true
                            visible: root.effectivePricingDescription.length > 0
                            implicitHeight: pricingNote.implicitHeight + 2 * Metrics.spacingMd
                            color: Colors.background
                            border.color: Colors.border
                            border.width: Metrics.borderWidth
                            radius: Metrics.radiusMd

                            Text {
                                id: pricingNote

                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.verticalCenter: parent.verticalCenter
                                anchors.margins: Metrics.spacingMd
                                text: root.effectiveFastModeDescription.length > 0
                                      ? root.effectivePricingDescription + " " + root.effectiveFastModeDescription
                                      : root.effectivePricingDescription
                                color: Colors.mutedForeground
                                font: Theme.fontSmall
                                wrapMode: Text.Wrap
                                textFormat: Text.PlainText
                            }
                        }
                    }
                }
            }

            SectionHeader {
                Layout.fillWidth: true
                visible: root.clipCount > 0
                title: qsTr("Clips")
            }

            EmptyState {
                Layout.fillWidth: true
                visible: root.clipCount === 0
                framed: false
                title: qsTr("No clips available")
                body: qsTr("This model has no local about clips.")
            }

            Flow {
                Layout.fillWidth: true
                visible: root.clipCount > 0
                spacing: Metrics.spacingLg

                Repeater {
                    model: root.clips

                    AbstractButton {
                        id: clipButton

                        required property var modelData
                        required property int index

                        width: Math.min(Metrics.contentWidthNarrow, Math.max(0, contentColumn.width))
                        height: width / Metrics.videoAspectRatio
                        hoverEnabled: true
                        focusPolicy: Qt.StrongFocus
                        onClicked: clipVideo.playing ? clipVideo.pause() : clipVideo.play()
                        onHoveredChanged: {
                            if (hovered)
                                clipVideo.play()
                            else {
                                clipVideo.pause()
                                clipVideo.seek(0)
                            }
                        }

                        Accessible.role: Accessible.Button
                        Accessible.name: clipVideo.playing ? qsTr("Pause clip") : qsTr("Play clip")
                        Accessible.description: qsTr("About clip %1").arg(index + 1)
                        Keys.onReturnPressed: function(event) {
                            if (!event.isAutoRepeat && clipButton.enabled)
                                clipButton.clicked();
                            event.accepted = clipButton.enabled;
                        }
                        Keys.onEnterPressed: function(event) {
                            if (!event.isAutoRepeat && clipButton.enabled)
                                clipButton.clicked();
                            event.accepted = clipButton.enabled;
                        }

                        background: Rectangle {
                            color: Colors.card
                            border.color: clipButton.activeFocus ? Colors.ring : Colors.border
                            border.width: clipButton.activeFocus ? Metrics.focusRingWidth : Metrics.borderWidth
                            radius: Metrics.radiusBase
                        }

                        contentItem: Item {
                            clip: true

                            Video {
                                id: clipVideo

                                anchors.fill: parent
                                source: String(clipButton.modelData)
                                autoPlay: false
                                loops: MediaPlayer.Infinite
                                muted: true
                                fillMode: VideoOutput.PreserveAspectCrop
                            }

                            Rectangle {
                                anchors.centerIn: parent
                                visible: !clipVideo.playing
                                width: Metrics.controlHeight
                                height: width
                                radius: Metrics.radiusFull
                                color: Colors.blackStrongMuted

                                Icon {
                                    anchors.centerIn: parent
                                    name: "play"
                                    size: Metrics.iconMd
                                    color: Colors.foreground
                                    Accessible.ignored: true
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
