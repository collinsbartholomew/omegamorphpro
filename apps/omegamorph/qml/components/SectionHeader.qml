import OmegaMorph
import QtQuick

Item {
    id: root

    default property alias actionData: actions.data
    property string text: ""
    property string title: ""
    property string description: ""
    property color titleColor: Colors.foreground
    property color descriptionColor: Colors.mutedForeground
    property color lineColor: Colors.border
    property bool showRule: false
    readonly property string effectiveTitle: title.length > 0 ? title : text
    readonly property bool mirrored: Application.layoutDirection === Qt.RightToLeft

    implicitWidth: heading.implicitWidth + (actions.width > 0 ? actions.width + Metrics.spacingLg : 0)
        + (hexGlyph.visible ? hexGlyph.width + Metrics.spacingSm : 0)
    // An empty header still occupies its title line, so the rule and the
    // heading below it never collapse.
    implicitHeight: Math.max(Theme.lineHeightTitle, layout.height)
            + (showRule ? Metrics.spacingSm + Metrics.dividerHeight : 0)
    LayoutMirroring.enabled: mirrored
    LayoutMirroring.childrenInherit: true

    Accessible.role: Accessible.Heading
    Accessible.name: root.effectiveTitle
    Accessible.description: root.description

    Row {
        id: layout

        anchors.left: parent.left
        anchors.right: parent.right
        spacing: Metrics.spacingLg
        layoutDirection: root.mirrored ? Qt.RightToLeft : Qt.LeftToRight

        // Hex glyph leading the section label (signature brand motif).
        Hexagon {
            id: hexGlyph

            visible: root.effectiveTitle.length > 0
            size: 10
            lineWidth: 1.5
            lineColor: root.titleColor
            y: textColumn.y + heading.y + (heading.height - height) / 2
            Accessible.ignored: true
        }

        Column {
            id: textColumn

            width: Math.max(0, root.width - (hexGlyph.visible ? hexGlyph.width + layout.spacing : 0)
                            - actions.width - (actions.width > 0 ? layout.spacing : 0))
            spacing: root.description.length > 0 ? Metrics.spacingXs : 0

            Text {
                id: heading

                width: parent.width
                text: root.effectiveTitle
                textFormat: Text.PlainText
                color: root.titleColor
                font: Theme.fontTitle
                elide: Text.ElideRight
                visible: text.length > 0
                Accessible.ignored: true
            }

            Text {
                width: parent.width
                text: root.description
                textFormat: Text.PlainText
                color: root.descriptionColor
                font: Theme.fontBody
                wrapMode: Text.Wrap
                visible: text.length > 0
                Accessible.ignored: true
            }
        }

        Item {
            id: actions

            width: childrenRect.width
            height: childrenRect.height
            anchors.verticalCenter: textColumn.verticalCenter
        }
    }

    Rectangle {
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: root.showRule ? Metrics.dividerHeight : 0
        visible: root.showRule
        color: root.lineColor
    }
}
