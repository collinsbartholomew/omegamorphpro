pragma ComponentBehavior: Bound
import OmegaMorph
import QtMultimedia
import QtQuick
import QtQuick.Controls as Controls
import QtQuick.Layouts

Item {
    id: root

    property bool reducedMotion: Application.styleHints.accessibility.motionPreference === Qt.ReducedMotion
    property bool compact: root.width < Metrics.breakpointSm
    property int currentUseCase: 0
    property int currentClip: 0
    property bool playing: !root.reducedMotion
    property bool cycleComplete: false
    property bool teardownStarted: false
    property int completedUseCases: 0
    property int pendingPosition: 0
    property bool restorePendingPosition: true
    property var failedSources: []
    property alias player: preview
    property alias tabFlickable: tabViewport
    readonly property var useCases: root.buildUseCases()
    readonly property var activeUseCase: root.useCaseAt(root.currentUseCase)
    readonly property var activeClip: root.clipFor(root.activeUseCase, root.currentClip)
    readonly property url currentSource: root.activeClip.source
    readonly property url currentPoster: root.activeClip.poster
    readonly property int variationCount: Math.max(0, root.activeUseCase.clips.length - 1)
    readonly property bool mediaUnavailable: root.sourceFailed(root.currentSource)
    readonly property string clipLabel: root.currentClip === 0
        ? qsTr("base clip")
        : qsTr("variation %1 of %2").arg(root.currentClip).arg(root.variationCount)
    readonly property real showcaseAspectRatio: 590.0 / 315.0
    readonly property int tabButtonHeight: root.compact ? Metrics.minimumTouchTarget : Metrics.controlHeightSm
    readonly property int tabTrackHeight: root.tabButtonHeight + 2 * Metrics.spacingXs

    signal cycleCompleted()

    objectName: "heroShowcase"
    implicitWidth: Metrics.videoWidth
    implicitHeight: showcaseColumn.implicitHeight

    Accessible.role: Accessible.Grouping
    Accessible.name: qsTr("Live video use cases")

    function padded(index) {
        return index < 10 ? "0" + index : String(index)
    }

    function makeClip(directory, index) {
        const stem = index === 0 ? "base" : root.padded(index)
        const base = "qrc:/homepage/hero/" + directory + "/"
        return {
            source: base + stem + ".webm",
            poster: base + stem + ".webp",
            thumb: index === 0 ? "" : base + "thumb-" + root.padded(index) + ".webp"
        }
    }

    function makeUseCase(id, label, directory, variations) {
        let clips = [root.makeClip(directory, 0)]
        for (let index = 1; index <= variations; ++index)
            clips.push(root.makeClip(directory, index))
        return { id: id, label: label, directory: directory, clips: clips }
    }

    function buildUseCases() {
        return [
            root.makeUseCase("virtual-try-on", qsTr("Virtual try-on"), "virtual-try-on", 5),
            root.makeUseCase("space-edit", qsTr("Space edit"), "space-edit", 4),
            root.makeUseCase("ad-transcreation", qsTr("Ad variations"), "ad-transcreation", 5),
            root.makeUseCase("social-engagement", qsTr("Social engagement"), "social-engagement", 5),
            root.makeUseCase("product-replacement", qsTr("Social monetization"), "product-replacement", 4),
            root.makeUseCase("live-shopping", qsTr("Live shopping"), "live-shopping", 5)
        ]
    }

    function useCaseAt(index) {
        if (root.useCases && index >= 0 && index < root.useCases.length)
            return root.useCases[index]
        return { id: "", label: "", directory: "", clips: [] }
    }

    function clipFor(useCase, index) {
        if (useCase && useCase.clips && index >= 0 && index < useCase.clips.length)
            return useCase.clips[index]
        return { source: "", poster: "", thumb: "" }
    }

    function sourceFailed(source) {
        return root.failedSources.indexOf(String(source)) >= 0
    }

    function syncPlayback() {
        if (root.teardownStarted)
            return
        if (root.playing && root.visible && !root.cycleComplete && preview.mediaStatus !== MediaPlayer.EndOfMedia)
            preview.play()
        else
            preview.pause()
    }

    function restorePosition() {
        if (root.teardownStarted || !root.restorePendingPosition)
            return
        if (preview.mediaStatus !== MediaPlayer.LoadedMedia && preview.mediaStatus !== MediaPlayer.BufferedMedia)
            return
        const duration = Math.max(0, preview.duration)
        preview.position = duration > 0 ? Math.min(root.pendingPosition, duration) : root.pendingPosition
        root.restorePendingPosition = false
        root.syncPlayback()
    }

    function loadClip(index, position, resetCycle) {
        if (index < 0 || index >= root.activeUseCase.clips.length)
            return
        preview.pause()
        root.pendingPosition = Math.max(0, Math.round(position))
        root.restorePendingPosition = true
        if (resetCycle) {
            root.completedUseCases = 0
            root.cycleComplete = false
        }
        root.currentClip = index
        restoreTimer.restart()
    }

    function selectVariation(index) {
        const target = root.currentClip === index ? 0 : index
        if (target < 0 || target >= root.activeUseCase.clips.length)
            return
        if (root.sourceFailed(root.activeUseCase.clips[target].source))
            return
        root.loadClip(target, preview.position, true)
    }

    function loadUseCase(index, resetCycle) {
        if (index < 0 || index >= root.useCases.length)
            return
        preview.pause()
        root.pendingPosition = 0
        root.restorePendingPosition = true
        if (resetCycle) {
            root.completedUseCases = 0
            root.cycleComplete = false
        }
        root.currentClip = 0
        root.currentUseCase = index
        restoreTimer.restart()
        tabVisibilityTimer.restart()
    }

    function selectUseCase(index) {
        root.loadUseCase(index, true)
    }

    function advanceUseCase() {
        root.completedUseCases += 1
        const next = (root.currentUseCase + 1) % root.useCases.length
        const complete = root.completedUseCases >= root.useCases.length
        root.loadUseCase(next, false)
        if (complete) {
            root.cycleComplete = true
            root.playing = false
            root.cycleCompleted()
        }
    }

    function advance() {
        if (root.teardownStarted || !root.playing || !root.visible || root.cycleComplete)
            return
        let next = root.currentClip + 1
        while (next < root.activeUseCase.clips.length
               && root.sourceFailed(root.activeUseCase.clips[next].source))
            next += 1
        if (next < root.activeUseCase.clips.length)
            root.loadClip(next, 0, false)
        else
            root.advanceUseCase()
    }

    function togglePlayback() {
        if (root.playing) {
            root.playing = false
            return
        }
        if (root.cycleComplete) {
            root.cycleComplete = false
            root.completedUseCases = 0
        }
        if (preview.mediaStatus === MediaPlayer.EndOfMedia)
            preview.position = 0
        root.playing = true
    }

    function handleMediaError() {
        if (root.teardownStarted)
            return
        const source = String(root.currentSource)
        if (root.failedSources.indexOf(source) < 0)
            root.failedSources = root.failedSources.concat([source])
        if (root.currentClip > 0)
            root.loadClip(0, preview.position, false)
        else if (root.playing && root.visible)
            root.advanceUseCase()
    }

    function focusUseCase(index) {
        const item = tabRepeater.itemAt(index)
        if (item !== null)
            item.forceActiveFocus(Qt.TabFocusReason)
    }

    function moveUseCase(index, step) {
        const next = (index + step + root.useCases.length) % root.useCases.length
        root.selectUseCase(next)
        Qt.callLater(function() {
            if (root && typeof root.focusUseCase === "function")
                root.focusUseCase(next)
        })
    }

    function ensureTabVisible(index) {
        const item = tabRepeater.itemAt(index)
        if (item === null || tabViewport.contentWidth <= tabViewport.width)
            return
        const left = item.x
        const right = left + item.width
        const leftGuard = previousTabButton.visible ? previousTabButton.width : 0
        const rightGuard = nextTabButton.visible ? nextTabButton.width : 0
        const visibleLeft = tabViewport.contentX + leftGuard
        const visibleRight = tabViewport.contentX + tabViewport.width - rightGuard
        if (left < visibleLeft)
            tabViewport.contentX = Math.max(0, left - leftGuard - Metrics.spacingXs)
        else if (right > visibleRight)
            tabViewport.contentX = Math.min(tabViewport.contentWidth - tabViewport.width,
                                            right - tabViewport.width + rightGuard + Metrics.spacingXs)
    }

    onReducedMotionChanged: {
        if (root.reducedMotion) {
            root.playing = false
            preview.pause()
        }
    }
    onPlayingChanged: root.syncPlayback()
    onVisibleChanged: root.syncPlayback()
    onCurrentUseCaseChanged: tabVisibilityTimer.restart()
    Component.onCompleted: root.syncPlayback()
    Component.onDestruction: {
        root.teardownStarted = true
        restoreTimer.stop()
        advanceTimer.stop()
        errorTimer.stop()
        tabVisibilityTimer.stop()
        preview.pause()
    }

    Timer {
        id: restoreTimer

        interval: 0
        repeat: false
        onTriggered: root.restorePosition()
    }

    Timer {
        id: advanceTimer

        interval: 0
        repeat: false
        onTriggered: root.advance()
    }

    Timer {
        id: errorTimer

        interval: 0
        repeat: false
        onTriggered: root.handleMediaError()
    }

    Timer {
        id: tabVisibilityTimer
        interval: 0
        repeat: false
        onTriggered: root.ensureTabVisible(root.currentUseCase)
    }

    ColumnLayout {
        id: showcaseColumn

        anchors.left: parent.left
        anchors.right: parent.right
        spacing: Metrics.spacingMd

        Rectangle {
            id: mediaFrame

            Layout.fillWidth: true
            Layout.preferredHeight: width / root.showcaseAspectRatio
            color: Colors.background
            radius: Metrics.radiusLg
            border.width: Metrics.borderWidth
            border.color: Colors.border
            clip: true

            Accessible.role: Accessible.StaticText
            Accessible.name: qsTr("%1, %2, %3")
                .arg(root.activeUseCase.label)
                .arg(root.playing ? qsTr("playing") : qsTr("paused"))
                .arg(root.mediaUnavailable ? qsTr("preview unavailable") : root.clipLabel)
            Accessible.description: qsTr("Hero media for the selected use case")

            Image {
                anchors.fill: parent
                source: root.currentPoster
                asynchronous: true
                fillMode: Image.PreserveAspectCrop
                sourceSize.width: Math.max(1, Math.round(width))
                sourceSize.height: Math.max(1, Math.round(height))
                Accessible.ignored: true
            }

            VideoOutput {
                id: heroVideoOutput

                anchors.fill: parent
                fillMode: VideoOutput.PreserveAspectCrop
                Accessible.ignored: true
            }

            MediaPlayer {
                id: preview

                source: root.currentSource
                autoPlay: false
                loops: MediaPlayer.Once
                videoOutput: heroVideoOutput
                audioOutput: AudioOutput {
                    muted: true
                }

                onMediaStatusChanged: {
                    root.restorePosition()
                    if (preview.mediaStatus === MediaPlayer.EndOfMedia)
                        advanceTimer.restart()
                }
                onErrorOccurred: errorTimer.restart()
            }

            Rectangle {
                id: variationTray

                anchors.right: parent.right
                anchors.bottom: parent.bottom
                anchors.rightMargin: Metrics.spacingMd
                anchors.bottomMargin: Metrics.spacingMd
                width: variationRow.implicitWidth + 2 * Metrics.spacingXs + Metrics.spacingSm
                height: variationRow.implicitHeight + 2 * Metrics.spacingXs
                radius: Metrics.radiusBase
                color: Colors.scrim
                border.width: Metrics.borderWidth
                border.color: Colors.border
                visible: root.variationCount > 0
                z: Theme.zRaised

                Row {
                    id: variationRow

                    anchors.centerIn: parent
                    anchors.rightMargin: Metrics.spacingSm
                    spacing: Metrics.spacingXs

                    Repeater {
                        model: root.activeUseCase.clips.length - 1

                        VariationThumbnail {
                            required property int index
                            readonly property int variationIndex: index + 1
                            readonly property var clipData: root.clipFor(root.activeUseCase, variationIndex)

                            visible: !root.sourceFailed(clipData.source)
                            thumbnailSource: clipData.thumb
                            variationNumber: variationIndex
                            selected: root.currentClip === variationIndex
                            compact: root.compact
                            onSelectionRequested: root.selectVariation(variationIndex)
                            onClearRequested: root.selectVariation(variationIndex)
                        }
                    }
                }

                Accessible.ignored: true
            }

            Rectangle {
                id: mediaUnavailablePill

                objectName: "heroMediaErrorPill"
                visible: root.mediaUnavailable
                anchors.left: parent.left
                anchors.bottom: parent.bottom
                anchors.leftMargin: Metrics.spacingMd
                anchors.bottomMargin: Metrics.spacingMd
                width: mediaUnavailableLabel.implicitWidth + 2 * Metrics.spacingMd
                height: mediaUnavailableLabel.implicitHeight + 2 * Metrics.spacingXs
                radius: Metrics.radiusFull
                color: Colors.errorMuted
                border.width: Metrics.borderWidth
                border.color: Colors.error
                z: Theme.zSticky
                Accessible.ignored: true

                Text {
                    id: mediaUnavailableLabel

                    anchors.centerIn: parent
                    text: qsTr("Preview unavailable")
                    color: Colors.error
                    font.family: Theme.fontMono.family
                    font.pixelSize: Theme.fontMonoSmall.pixelSize
                    font.letterSpacing: Theme.trackingWide
                    textFormat: Text.PlainText
                    Accessible.ignored: true
                }
            }

            IconButton {
                id: playbackButton

                objectName: "showcasePlaybackButton"
                anchors.top: parent.top
                anchors.right: parent.right
                anchors.topMargin: Metrics.spacingMd
                anchors.rightMargin: Metrics.spacingMd
                width: root.compact ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
                height: width
                padding: 0
                normalBackground: Colors.scrimSoft
                hoveredBackground: Colors.scrim
                pressedBackground: Colors.scrim
                foregroundColor: Colors.foreground
                accessibleName: root.playing ? qsTr("Pause showcase") : qsTr("Play showcase")
                accessibleDescription: root.cycleComplete
                                       ? qsTr("Restart the complete use-case cycle")
                                       : qsTr("Toggle showcase playback")
                z: Theme.zSticky
                onClicked: root.togglePlayback()

                contentItem: Icon {
                    anchors.centerIn: parent
                    name: root.playing ? "pause" : "play"
                    size: Metrics.iconSm
                    color: Colors.foreground
                    filled: !root.playing
                    Accessible.ignored: true
                }
            }
        }

        Item {
            id: tabFrame

            Layout.fillWidth: true
            Layout.preferredHeight: root.tabTrackHeight

            Rectangle {
                anchors.fill: parent
                radius: Metrics.radiusFull
                color: Colors.card
                Accessible.ignored: true
            }

            Flickable {
                id: tabViewport

                anchors.fill: parent
                anchors.leftMargin: Metrics.spacingXs
                anchors.rightMargin: Metrics.spacingXs
                contentWidth: tabRow.width
                contentHeight: height
                flickableDirection: Flickable.HorizontalFlick
                boundsBehavior: Flickable.StopAtBounds
                interactive: contentWidth > width
                clip: true

                Accessible.role: Accessible.PageTabList
                Accessible.name: qsTr("Use cases")

                Row {
                    id: tabRow

                    height: root.tabButtonHeight
                    spacing: Metrics.spacingXs

                    Repeater {
                        id: tabRepeater

                        model: root.useCases

                        Controls.Button {
                            id: useCaseButton

                            required property int index
                            required property var modelData
                            readonly property int naturalWidth: tabLabel.implicitWidth + 2 * Metrics.spacingMd
                            readonly property alias tabText: tabLabel
                            readonly property bool labelFullyVisible: useCaseButton.x >= tabViewport.contentX
                                                                   + (previousTabButton.visible ? previousTabButton.width : 0) - 0.5
                                                                   && useCaseButton.x + useCaseButton.width
                                                                      <= tabViewport.contentX + tabViewport.width
                                                                         - (nextTabButton.visible ? nextTabButton.width : 0) + 0.5

                            width: Math.max(naturalWidth,
                                            (tabViewport.width - (root.useCases.length - 1) * Metrics.spacingXs)
                                            / root.useCases.length)
                            height: root.tabButtonHeight
                            padding: 0
                            focusPolicy: Qt.StrongFocus
                            hoverEnabled: true
                            Accessible.role: Accessible.PageTab
                            Accessible.name: modelData.label
                            Accessible.description: qsTr("Use case %1 of %2").arg(index + 1).arg(root.useCases.length)
                            Accessible.selected: root.currentUseCase === index
                            onClicked: root.selectUseCase(index)
                            Keys.onReturnPressed: function(event) {
                                if (!event.isAutoRepeat && useCaseButton.enabled)
                                    useCaseButton.clicked();
                                event.accepted = useCaseButton.enabled;
                            }
                            Keys.onEnterPressed: function(event) {
                                if (!event.isAutoRepeat && useCaseButton.enabled)
                                    useCaseButton.clicked();
                                event.accepted = useCaseButton.enabled;
                            }
                            Keys.onPressed: function(event) {
                                switch (event.key) {
                                case Qt.Key_Left:
                                    root.moveUseCase(index, -1)
                                    event.accepted = true
                                    break
                                case Qt.Key_Right:
                                    root.moveUseCase(index, 1)
                                    event.accepted = true
                                    break
                                case Qt.Key_Home:
                                    root.selectUseCase(0)
                                    Qt.callLater(function() {
                                        root.focusUseCase(0)
                                    })
                                    event.accepted = true
                                    break
                                case Qt.Key_End:
                                    const last = root.useCases.length - 1
                                    root.selectUseCase(last)
                                    Qt.callLater(function() {
                                        root.focusUseCase(last)
                                    })
                                    event.accepted = true
                                    break
                                default:
                                    event.accepted = false
                                    break
                                }
                            }

                            background: Rectangle {
                                radius: Metrics.radiusFull
                                color: root.currentUseCase === useCaseButton.index ? Colors.primary
                                                                                   : useCaseButton.down ? Colors.secondary
                                                                                                        : useCaseButton.hovered ? Colors.mutedSurface
                                                                                                                                : Colors.transparent
                                border.width: useCaseButton.visualFocus ? Metrics.focusRingWidth : 0
                                border.color: Colors.ring
                            }

                            contentItem: Text {
                                id: tabLabel

                                readonly property bool isActive: root.currentUseCase === useCaseButton.index

                                text: useCaseButton.modelData.label
                                color: tabLabel.isActive ? Colors.primaryForeground
                                                        : useCaseButton.hovered ? Colors.foreground
                                                                               : Colors.mutedForeground
                                font.family: Theme.fontBody.family
                                font.pixelSize: Theme.fontBody.pixelSize
                                font.weight: root.currentUseCase === useCaseButton.index
                                             ? Theme.fontWeightMedium : Theme.fontWeightRegular
                                font.letterSpacing: Theme.trackingWide
                                horizontalAlignment: Text.AlignHCenter
                                verticalAlignment: Text.AlignVCenter
                                visible: useCaseButton.labelFullyVisible
                                         || root.currentUseCase === useCaseButton.index
                                elide: Text.ElideRight
                                textFormat: Text.PlainText
                                Accessible.ignored: true
                            }
                        }
                    }
                }

                onWidthChanged: tabVisibilityTimer.restart()
            }

            IconButton {
                id: previousTabButton

                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                width: root.compact ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
                height: width
                padding: 0
                visible: tabViewport.contentWidth > tabViewport.width && tabViewport.contentX > 0
                normalBackground: Colors.card
                hoveredBackground: Colors.secondary
                iconText: "‹"
                iconSize: Metrics.iconLg
                accessibleName: qsTr("Scroll use cases left")
                onClicked: tabViewport.contentX = Math.max(0, tabViewport.contentX - 2 * Metrics.spacing5xl)
            }

            IconButton {
                id: nextTabButton

                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                width: root.compact ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
                height: width
                padding: 0
                visible: tabViewport.contentWidth > tabViewport.width
                         && tabViewport.contentX < tabViewport.contentWidth - tabViewport.width - Metrics.spacingXs
                normalBackground: Colors.card
                hoveredBackground: Colors.secondary
                iconText: "›"
                iconSize: Metrics.iconLg
                accessibleName: qsTr("Scroll use cases right")
                onClicked: tabViewport.contentX = Math.min(tabViewport.contentWidth - tabViewport.width,
                                                           tabViewport.contentX + 2 * Metrics.spacing5xl)
            }
        }
    }
}
