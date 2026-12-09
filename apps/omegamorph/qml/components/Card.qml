import OmegaMorph
import QtQuick

Rectangle {
    id: root

    default property alias contentData: content.data
    property alias contentItem: content
    property real contentPadding: Metrics.cardPadding

    implicitWidth: content.childrenRect.width + 2 * contentPadding
    implicitHeight: content.childrenRect.height + 2 * contentPadding
    color: Colors.card
    border.width: Metrics.borderWidth
    border.color: Colors.border
    radius: Metrics.radiusBase

    Accessible.role: Accessible.Grouping

    Item {
        id: content

        anchors.fill: parent
        anchors.margins: root.contentPadding
    }
}
