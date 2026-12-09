import OmegaMorph
import QtQuick
import QtQuick.Controls
import QtQuick.Window

ToolTip {
    id: root

    property bool shown: false
    property int showDelay: 0
    property real maxWidth: Metrics.tooltipMaxWidth
    property bool arrowVisible: true
    property bool displayed: false

    readonly property real effectiveMaxWidth: Math.max(Metrics.spacing3xl, Math.min(maxWidth, root.parent && root.parent.Window.window ? root.parent.Window.window.width - Metrics.spacingLg : maxWidth))

    visible: displayed && text.length > 0
    width: Math.min(label.implicitWidth + leftPadding + rightPadding, effectiveMaxWidth)
    height: implicitHeight
    implicitHeight: label.implicitHeight + topPadding + bottomPadding
    leftPadding: Metrics.spacingMd
    rightPadding: Metrics.spacingMd
    topPadding: Metrics.spacingSm
    bottomPadding: Metrics.spacingSm
    delay: 0
    timeout: -1
    closePolicy: Popup.CloseOnEscape
    z: Theme.zTooltip

    contentItem: Text {
        id: label

        text: root.text
        width: Math.min(implicitWidth, root.effectiveMaxWidth - root.leftPadding - root.rightPadding)
        color: Colors.textPrimary
        font: Theme.fontSmall
        wrapMode: Text.Wrap
        horizontalAlignment: Text.AlignHCenter
        textFormat: Text.PlainText
        Accessible.role: Accessible.ToolTip
        Accessible.name: root.text
        Accessible.focusable: false
    }

    background: Rectangle {
        color: Colors.surfaceElevated
        border.color: Colors.border
        border.width: Metrics.borderWidth
        radius: Metrics.radiusMd
        Accessible.ignored: true

        Rectangle {
            visible: root.arrowVisible
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: parent.bottom
            anchors.topMargin: -Metrics.spacingXs
            width: Metrics.spacingSm
            height: Metrics.spacingSm
            rotation: 45
            color: parent.color
            Accessible.ignored: true
        }
    }

    Timer {
        id: delayTimer

        interval: Math.max(1, root.showDelay)
        onTriggered: root.displayed = root.shown && root.text.length > 0
    }

    function updateVisibility() {
        delayTimer.stop()
        if (!shown || text.length === 0) {
            displayed = false
            return
        }
        if (showDelay > 0)
            delayTimer.restart()
        else
            displayed = true
    }

    onShownChanged: updateVisibility()
    onTextChanged: updateVisibility()
    onClosed: displayed = false
    Component.onCompleted: updateVisibility()
}
