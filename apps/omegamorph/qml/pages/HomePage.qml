pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import "../home"

Item {
    id: root

    property bool reducedMotion: Application.styleHints.accessibility.motionPreference === Qt.ReducedMotion
    readonly property bool compact: root.width < Metrics.breakpointSm
    readonly property bool narrow: root.width < Metrics.mobileBreakpoint
    readonly property bool sideBySide: root.width >= Metrics.tabletBreakpoint
    readonly property int pagePadding: root.width >= Metrics.desktopBreakpoint ? Metrics.pagePaddingWide
                                                                              : root.narrow ? Metrics.pagePaddingMobile
                                                                                            : Metrics.pagePadding
    readonly property real availableWidth: Math.max(0, root.width - 2 * root.pagePadding - (root.narrow ? Metrics.scrollBarSize + Metrics.spacingSm : 0))
    readonly property int modelColumns: root.sideBySide ? 3 : root.availableWidth >= Metrics.breakpointSm ? 2 : 1
    readonly property var modelCards: [
        {
            id: "lucy",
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
                spacing: 0
                Layout.rightMargin: root.narrow ? Metrics.scrollBarSize + Metrics.spacingSm : 0

                GridLayout {
                    id: heroGrid

                    Layout.fillWidth: true
                    columns: root.sideBySide ? 2 : 1
                    columnSpacing: root.sideBySide ? Metrics.spacing2xl : 0
                    rowSpacing: root.sideBySide ? 0 : Metrics.spacing2xl

                    ColumnLayout {
                        id: heroCopy

                        Layout.fillWidth: !root.sideBySide
                        Layout.preferredWidth: root.sideBySide ? Metrics.contentWidthNarrow : root.availableWidth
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
                                font: root.compact ? Theme.fontDisplay : Theme.fontHeroCompact
                                lineHeightMode: Text.FixedHeight
                                lineHeight: root.compact ? Theme.lineHeightDisplay : Theme.lineHeightHeroCompact
                                wrapMode: Text.WordWrap
                                maximumLineCount: root.narrow ? 6 : 3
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

                        Flow {
                            Layout.fillWidth: true
                            Layout.preferredHeight: implicitHeight
                            spacing: Metrics.spacingSm

                            PrimaryButton {
                                id: primaryCta

                                objectName: "tryNowButton"
                                width: root.compact ? parent.width : Math.min(implicitWidth, parent.width)
                                height: root.narrow ? Metrics.minimumTouchTarget : implicitHeight
                                text: qsTr("Try Now →")
                                accessibleName: qsTr("Try Lucy now")
                                accessibleDescription: qsTr("Open the Lucy live video editor")
                                onClicked: App.navigateTo("/models/lucy")
                            }

                            SecondaryButton {
                                id: secondaryCta

                                objectName: "apiGuideButton"
                                width: root.compact ? parent.width : Math.min(implicitWidth, parent.width)
                                height: root.narrow ? Metrics.minimumTouchTarget : implicitHeight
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
