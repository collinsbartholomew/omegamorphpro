pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Controls as Controls

Item {
    id: root

    property url thumbnailSource
    property int variationNumber: 1
    property bool selected: false
    property bool compact: false

    signal selectionRequested()
    signal clearRequested()

    readonly property int chipSize: Metrics.minimumTouchTarget

    implicitWidth: root.chipSize + (root.selected ? Metrics.spacingSm : 0)
    implicitHeight: root.chipSize + Metrics.spacingSm
    width: implicitWidth
    height: implicitHeight

    Controls.Button {
        id: thumbnailButton

        anchors.left: parent.left
        anchors.bottom: parent.bottom
        width: root.chipSize
        height: root.chipSize
        padding: Metrics.borderWidthStrong
        focusPolicy: Qt.StrongFocus
        hoverEnabled: true
        Accessible.role: Accessible.Button
        Accessible.name: qsTr("VARIATION %1").arg(root.variationNumber)
        Accessible.description: root.selected ? qsTr("SELECTED VARIATION") : qsTr("SHOW THIS VARIATION")
        Accessible.pressed: root.selected
        Keys.onReturnPressed: function(event) {
            if (!event.isAutoRepeat && thumbnailButton.enabled)
                thumbnailButton.clicked();
            event.accepted = thumbnailButton.enabled;
        }
        Keys.onEnterPressed: function(event) {
            if (!event.isAutoRepeat && thumbnailButton.enabled)
                thumbnailButton.clicked();
            event.accepted = thumbnailButton.enabled;
        }
        onClicked: root.selectionRequested()

        background: Rectangle {
            radius: Metrics.radiusSm
            color: thumbnailButton.hovered ? Colors.surfaceHover : Colors.background
            border.width: root.selected || thumbnailButton.visualFocus ? Metrics.borderWidthStrong
                                                                       : Metrics.borderWidth
            border.color: thumbnailButton.visualFocus ? Colors.ring
                                                     : root.selected ? Colors.accent : Colors.borderSubtle
        }

        contentItem: Image {
            source: root.thumbnailSource
            asynchronous: true
            fillMode: Image.PreserveAspectCrop
            sourceSize.width: root.chipSize
            sourceSize.height: root.chipSize
            Accessible.ignored: true
        }
    }

    IconButton {
        id: clearButton

        anchors.right: parent.right
        anchors.top: parent.top
        width: root.compact ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
        height: width
        padding: 0
        visible: root.selected
        normalBackground: Colors.primary
        hoveredBackground: Colors.primaryHover
        pressedBackground: Colors.primaryPressed
        foregroundColor: Colors.primaryForeground
        iconText: "×"
        iconSize: Metrics.iconSm
        accessibleName: qsTr("CLEAR VARIATION")
        accessibleDescription: qsTr("RETURN TO THE BASE CLIP")
        z: Theme.zRaised
        onClicked: root.clearRequested()
    }
}
