import QtQuick
import OmegaMorph

TextField {
    id: control

    signal cleared()

    placeholderText: qsTr("SEARCH")
    accessibleName: qsTr("SEARCH")
    leftPadding: Metrics.spacing2xl + Metrics.spacingXs
    rightPadding: clearButton.visible ? clearButton.width + 2 * Metrics.spacingXs : Metrics.spacingMd
    Accessible.searchEdit: true

    Icon {
        id: searchIcon

        objectName: "searchIcon"
        anchors.left: control.left
        anchors.leftMargin: control.leftPadding - width - Metrics.spacingXs
        anchors.verticalCenter: control.verticalCenter
        name: "search"
        size: Metrics.iconSm
        color: Colors.mutedForeground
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
        iconSize: Metrics.iconXs
        accessibleName: qsTr("CLEAR SEARCH")
        onClicked: {
            control.clear()
            control.forceActiveFocus()
            control.cleared()
        }
    }
}
