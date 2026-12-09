pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "../home"

Item {
    id: root

    property bool reducedMotion: Application.styleHints.accessibility.motionPreference === Qt.ReducedMotion
    readonly property bool windowCompact: App.windowWidth < Metrics.breakpointSm
    readonly property bool windowNarrow: App.windowWidth < Metrics.mobileBreakpoint
    readonly property bool windowSideBySide: App.windowWidth >= Metrics.tabletBreakpoint
    readonly property int pagePadding: App.windowWidth >= Metrics.wideBreakpoint ? Metrics.pagePaddingWide
                                                                                : root.windowNarrow ? Metrics.pagePaddingMobile
                                                                                                    : Metrics.pagePadding
    readonly property real availableWidth: Math.max(0, root.width - 2 * root.pagePadding - (root.windowNarrow ? Metrics.scrollBarSize + Metrics.spacingSm : 0))
    readonly property int modelColumns: root.windowSideBySide ? 3 : root.availableWidth >= Metrics.breakpointSm ? 2 : 1
    // Capability badges come from the model registries, so a card never
    // advertises a surface the workspace does not actually open.
    readonly property var registries: ({
        "lucy": lucyRegistry.registry,
        "lucy-vton": tryOnRegistry.registry,
        "lucy-restyle": restyleRegistry.registry
    })
    readonly property var modelCards: [
        {
            id: "lucy",
            family: "lucy",
            title: qsTr("Lucy"),
            description: qsTr("Live video editing"),
            route: "/models/lucy",
            video: "qrc:/homepage/models/lucy-edit.webm",
            poster: "qrc:/homepage/models/lucy-edit.webp",
            icon: "qrc:/icons/models/v2/lucy-edit-live.svg",
            hoverIcon: "qrc:/icons/models/v2/lucy-edit-live-hover.svg"
        },
        {
            id: "virtual-try-on",
            family: "lucy-vton",
            title: qsTr("Virtual Try-On"),
            description: qsTr("Garment swap"),
            route: "/models/lucy-vton",
            video: "qrc:/homepage/models/lucy-vton.webm",
            poster: "qrc:/homepage/models/lucy-vton.webp",
            icon: "qrc:/icons/models/v2/lucy-vton-live.svg",
            hoverIcon: "qrc:/icons/models/v2/lucy-vton-live-hover.svg"
        },
        {
            id: "restyle",
            family: "lucy-restyle",
            title: qsTr("Restyle"),
            description: qsTr("Video restyling"),
            route: "/models/lucy-restyle",
            video: "qrc:/homepage/models/lucy-restyle.webm",
            poster: "qrc:/homepage/models/lucy-restyle.webp",
            icon: "qrc:/icons/models/v2/lucy-restyle-live.svg",
            hoverIcon: "qrc:/icons/models/v2/lucy-restyle-live-hover.svg"
        }
    ]
    property alias showcase: heroShowcase
    property alias flickable: pageFlickable
    property alias tryNowButton: primaryCta
    property alias apiGuideButton: secondaryCta
    property alias footer: homeFooter
    property alias modelCardRepeater: modelCardRepeater

    LucyRegistry {
        id: lucyRegistry
    }

    TryOnRegistry {
        id: tryOnRegistry
    }

    RestyleRegistry {
        id: restyleRegistry
    }

    objectName: "homePage"
    implicitWidth: Metrics.contentWidthWide
    implicitHeight: Metrics.windowHeight
    clip: true

    Accessible.role: Accessible.Grouping
    Accessible.name: qsTr("Home")
    Accessible.description: qsTr("Explore live video editing, virtual try-on, and video restyling workspaces")
    Accessible.focusable: false

    function focusPage() {
        pageHeading.forceActiveFocus(Qt.OtherFocusReason)
    }

    function openApiGuide() {
        App.navigateTo("/models/lucy?tab=api")
    }

    function scrollToTop() {
        pageFlickable.contentY = 0
    }

    function capabilityBadges(family) {
        const registry = root.registries[family]
        if (registry === undefined || registry === null)
            return []
        const badges = []
        const realtime = registry.realtimeVersions
        if (realtime !== undefined && realtime !== null && realtime.length > 0)
            badges.push(qsTr("Realtime"))
        const batch = registry.batchVersions
        if (batch !== undefined && batch !== null && batch.length > 0)
            badges.push(qsTr("Batch"))
        return badges
    }

    Flickable {
        id: pageFlickable

        anchors.fill: parent
        contentWidth: width
        contentHeight: pageContainer.height
        flickableDirection: Flickable.VerticalFlick
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height
        clip: true

        ScrollBar.vertical: StyledScrollBar {
            accessibleName: qsTr("Home page scroll bar")
        }

        Item {
            id: pageContainer

            width: pageFlickable.width
            height: Math.max(pageFlickable.height, pageColumn.implicitHeight + 2 * root.pagePadding)

            ColumnLayout {
                id: pageColumn

                x: Math.max(root.pagePadding, (parent.width - width) / 2)
                y: root.pagePadding
                width: Math.min(Metrics.contentMaxWidth, root.availableWidth)
                height: Math.max(implicitHeight, pageContainer.height - 2 * root.pagePadding)
                spacing: Metrics.spacingNone

                GridLayout {
                    id: heroGrid

                    Layout.fillWidth: true
                    columns: root.windowSideBySide ? 2 : 1
                    columnSpacing: root.windowSideBySide ? Metrics.spacing2xl : 0
                    rowSpacing: root.windowSideBySide ? 0 : Metrics.spacing2xl

                    ColumnLayout {
                        id: heroCopy

                        Layout.fillWidth: !root.windowSideBySide
                        Layout.preferredWidth: root.windowSideBySide ? Metrics.contentWidthNarrow : root.availableWidth
                        Layout.alignment: Qt.AlignVCenter
                        spacing: Metrics.spacingXl

                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: Metrics.spacingLg

                            Text {
                                id: pageHeading

                                Layout.fillWidth: true
                                activeFocusOnTab: false
                                text: qsTr("Every industry\nthat runs on video\njust went live")
                                color: Colors.foreground
                                font: root.windowCompact ? Theme.fontDisplay : Theme.fontHeroCompact
                                lineHeightMode: Text.FixedHeight
                                lineHeight: root.windowCompact ? Theme.lineHeightDisplay : Theme.lineHeightHeroCompact
                                wrapMode: Text.WordWrap
                                maximumLineCount: root.windowNarrow ? 6 : 3
                                elide: Text.ElideRight
                                textFormat: Text.PlainText
                                Accessible.role: Accessible.Heading
                                Accessible.name: text.replace(/\n/g, " ")
                                Accessible.focusable: true
                            }

                            Text {
                                Layout.fillWidth: true
                                Layout.maximumWidth: Metrics.contentWidthNarrow
                                text: qsTr("Lucy gives enterprises, brands, creators, and viewers a live canvas - the fastest, most seamless editing experience ever built.")
                                color: Colors.mutedForeground
                                font.family: Theme.fontBody.family
                                font.pixelSize: Theme.fontBody.pixelSize
                                font.weight: Theme.fontWeightMedium
                                lineHeightMode: Text.FixedHeight
                                lineHeight: Theme.lineHeightBody
                                wrapMode: Text.WordWrap
                                textFormat: Text.PlainText
                                Accessible.name: text
                            }
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: Metrics.spacingSm

                            PrimaryButton {
                                id: primaryCta

                                objectName: "tryNowButton"
                                Layout.maximumWidth: root.availableWidth
                                Layout.preferredHeight: root.windowNarrow ? Metrics.minimumTouchTarget : implicitHeight
                                text: qsTr("Try Now →")
                                accessibleName: qsTr("Try Lucy now")
                                accessibleDescription: qsTr("Open the Lucy live video editor")
                                onClicked: App.navigateTo("/models/lucy")
                            }

                            SecondaryButton {
                                id: secondaryCta

                                objectName: "apiGuideButton"
                                Layout.maximumWidth: root.availableWidth
                                Layout.preferredHeight: root.windowNarrow ? Metrics.minimumTouchTarget : implicitHeight
                                text: qsTr("API quickstart guide")
                                normalBackground: Colors.background
                                hoveredBackground: Colors.secondary
                                accessibleName: qsTr("Open API quickstart guide")
                                accessibleDescription: qsTr("Open the local Lucy API guide")
                                onClicked: root.openApiGuide()
                            }
                        }
                    }

                    HeroShowcase {
                        id: heroShowcase

                        Layout.fillWidth: true
                        reducedMotion: root.reducedMotion
                    }
                }

                GridLayout {
                    id: modelGrid

                    Layout.fillWidth: true
                    Layout.topMargin: Metrics.spacing2xl
                    columns: root.modelColumns
                    columnSpacing: Metrics.spacingXl - Metrics.spacing2xs
                    rowSpacing: Metrics.spacingXl - Metrics.spacing2xs

                    Repeater {
                        id: modelCardRepeater

                        model: root.modelCards

                        ModelCard {
                            required property var modelData

                            Layout.fillWidth: true
                            Layout.preferredHeight: implicitHeight
                            objectName: modelData.id + "ModelCard"
                            title: modelData.title
                            description: modelData.description
                            route: modelData.route
                            badges: root.capabilityBadges(modelData.family)
                            videoSource: modelData.video
                            posterSource: modelData.poster
                            iconSource: modelData.icon
                            hoverIconSource: modelData.hoverIcon
                            reducedMotion: root.reducedMotion
                            Accessible.description: qsTr("Open the %1 workspace: %2").arg(modelData.title).arg(modelData.description)
                            onClicked: App.navigateTo(modelData.route)
                        }
                    }
                }

                Item {
                    Layout.fillHeight: true
                    Layout.minimumHeight: Metrics.spacingXl
                }

                HomeFooter {
                    id: homeFooter

                    Layout.fillWidth: true
                    onDocumentationRequested: root.openApiGuide()
                    onContactRequested: App.openDialog("contact")
                    onAccessKeysRequested: App.openAccessKeys()
                }
            }
        }
    }
}
