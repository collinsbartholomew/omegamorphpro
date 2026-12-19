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
    readonly property int modelColumns: root.windowNarrow ? 1 : root.windowSideBySide ? 3 : 2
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
            title: qsTr("LUCY"),
            description: qsTr("LIVE VIDEO EDITING"),
            route: "/models/lucy",
            video: "qrc:/homepage/models/lucy-edit.webm",
            poster: "qrc:/homepage/models/lucy-edit.webp",
            icon: "qrc:/icons/models/v2/lucy-edit-live.svg",
            hoverIcon: "qrc:/icons/models/v2/lucy-edit-live-hover.svg"
        },
        {
            id: "virtual-try-on",
            family: "lucy-vton",
            title: qsTr("VIRTUAL TRY-ON"),
            description: qsTr("GARMENT SWAP"),
            route: "/models/lucy-vton",
            video: "qrc:/homepage/models/lucy-vton.webm",
            poster: "qrc:/homepage/models/lucy-vton.webp",
            icon: "qrc:/icons/models/v2/lucy-vton-live.svg",
            hoverIcon: "qrc:/icons/models/v2/lucy-vton-live-hover.svg"
        },
        {
            id: "restyle",
            family: "lucy-restyle",
            title: qsTr("RESTYLE"),
            description: qsTr("VIDEO RESTYLING"),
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
    Accessible.name: qsTr("HOME")
    Accessible.description: qsTr("EXPLORE LIVE VIDEO EDITING, VIRTUAL TRY-ON, AND VIDEO RESTYLING WORKSPACES")
    Accessible.focusable: false

    function focusPage() {
        pageHeading.forceActiveFocus(Qt.OtherFocusReason)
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
            badges.push(qsTr("REALTIME"))
        const batch = registry.batchVersions
        if (batch !== undefined && batch !== null && batch.length > 0)
            badges.push(qsTr("BATCH"))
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
            accessibleName: qsTr("HOME PAGE SCROLL BAR")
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
                                text: qsTr("EVERY INDUSTRY\nTHAT RUNS ON VIDEO\nJUST WENT LIVE")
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
                                text: qsTr("LUCY GIVES ENTERPRISES, BRANDS, CREATORS, AND VIEWERS A LIVE CANVAS - THE FASTEST, MOST SEAMLESS EDITING EXPERIENCE EVER BUILT.")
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
                                text: qsTr("TRY NOW →")
                                accessibleName: qsTr("TRY LUCY NOW")
                                accessibleDescription: qsTr("OPEN THE LUCY LIVE VIDEO EDITOR")
                                onClicked: App.navigateTo("/models/lucy")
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
                            Accessible.description: qsTr("OPEN THE %1 WORKSPACE: %2").arg(modelData.title).arg(modelData.description)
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
                    onContactRequested: App.openDialog("contact")
                    onAccessKeysRequested: App.openAccessKeys()
                }
            }
        }
    }
}
