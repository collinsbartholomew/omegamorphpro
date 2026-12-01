import QtQuick
import QtQuick.Shapes
import OmegaMorph

TextField {
    id: control

    signal cleared()

    placeholderText: qsTr("Search")
    accessibleName: qsTr("Search")
    leftPadding: Metrics.spacing2xl + Metrics.spacingXs
    rightPadding: clearButton.visible ? clearButton.width + 2 * Metrics.spacingXs : Metrics.spacingMd
    Accessible.searchEdit: true

    Shape {
        id: searchIndicator

        anchors.left: control.left
        anchors.leftMargin: Metrics.spacingMd
        anchors.verticalCenter: control.verticalCenter
        width: Metrics.spacingLg
        height: Metrics.spacingLg
        Accessible.ignored: true

        transform: Scale {
            origin.x: 0
            origin.y: 0
            xScale: searchIndicator.width / 24
            yScale: searchIndicator.height / 24
        }

        ShapePath {
            strokeColor: Colors.mutedForeground
            strokeWidth: 2
            fillColor: Colors.transparent
            capStyle: ShapePath.RoundCap
            joinStyle: ShapePath.RoundJoin

            PathSvg {
                path: "M11 19a8 8 0 1 0 0-16 8 8 0 0 0 0 16z M21 21l-4.3-4.3"
            }
        }
    }

    IconButton {
        id: clearButton

        anchors.right: control.right
        anchors.rightMargin: Metrics.spacingXs
        anchors.verticalCenter: control.verticalCenter
        width: Platform.mobile ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
        height: Platform.mobile ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
        visible: control.text.length > 0 && control.enabled && !control.readOnly
        iconText: "×"
        iconSize: Metrics.spacingMd
        accessibleName: qsTr("Clear search")
        onClicked: {
            control.clear()
            control.forceActiveFocus()
            control.cleared()
        }
    }
}
