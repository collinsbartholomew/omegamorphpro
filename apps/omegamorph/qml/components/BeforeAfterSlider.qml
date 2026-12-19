import OmegaMorph
import QtQuick
import QtQuick.Controls

Slider {
    id: root

    property url beforeSource: ""
    property url afterSource: ""
    property string beforeLabel: qsTr("SAMPLE")
    property string afterLabel: qsTr("PREVIEW")
    property string comparisonLabel: qsTr("COMPARE THE SAMPLE IMAGE WITH THE PREVIEW")
    property real keyboardStep: 5

    readonly property bool hasBefore: root.beforeSource.toString().length > 0
    readonly property bool hasAfter: root.afterSource.toString().length > 0
    readonly property real dividerPosition: root.visualPosition * width

    signal comparisonChanged(real value)

    function setPosition(horizontalPosition) {
        if (width <= 0)
            return
        value = Math.max(from, Math.min(to, from + horizontalPosition / width * (to - from)))
    }

    from: 0
    to: 100
    value: 50
    stepSize: root.keyboardStep
    snapMode: Slider.NoSnap
    live: true
    padding: 0
    implicitWidth: Metrics.comparisonSliderWidth
    implicitHeight: Math.max(Metrics.comparisonSliderMinHeight, width * 9 / 16)
    focusPolicy: Qt.StrongFocus
    Accessible.role: Accessible.Slider
    Accessible.name: root.comparisonLabel
    Accessible.description: qsTr("DRAG TO COMPARE. USE THE LEFT AND RIGHT ARROW KEYS TO MOVE BY %1 PERCENT, HOME FOR THE SAMPLE, AND END FOR THE PREVIEW.").arg(root.keyboardStep)
    onValueChanged: root.comparisonChanged(root.value)
    Keys.onPressed: function(event) {
        if (!root.enabled) {
            event.accepted = false
            return
        }
        switch (event.key) {
        case Qt.Key_Left:
            value = Math.max(from, value - root.keyboardStep)
            break
        case Qt.Key_Right:
            value = Math.min(to, value + root.keyboardStep)
            break
        case Qt.Key_Home:
            value = from
            break
        case Qt.Key_End:
            value = to
            break
        default:
            event.accepted = false
            return
        }
        event.accepted = true
    }

    background: Item {
        implicitWidth: root.implicitWidth
        implicitHeight: root.implicitHeight

        Rectangle {
            anchors.fill: parent
            radius: Metrics.radiusBase
            color: Colors.mutedSurface
            border.width: root.activeFocus ? Metrics.borderWidthStrong : Metrics.borderWidth
            border.color: root.activeFocus ? Colors.foreground : Colors.border
        }

        Item {
            anchors.fill: parent
            anchors.margins: Metrics.borderWidth
            clip: true

            Image {
                id: afterImage

                anchors.fill: parent
                visible: root.hasAfter && status !== Image.Error
                source: root.afterSource
                sourceSize.width: Math.max(1, Math.min(1920, Math.ceil(width)))
                sourceSize.height: Math.max(1, Math.min(1080, Math.ceil(height)))
                asynchronous: true
                fillMode: Image.PreserveAspectCrop
                Accessible.ignored: true
            }

            Item {
                anchors.left: parent.left
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                width: root.dividerPosition
                clip: true

                Image {
                    id: beforeImage

                    width: root.width - Metrics.borderWidthStrong
                    height: parent.height
                    visible: root.hasBefore && status !== Image.Error
                    source: root.beforeSource
                    sourceSize.width: Math.max(1, Math.min(1920, Math.ceil(width)))
                    sourceSize.height: Math.max(1, Math.min(1080, Math.ceil(height)))
                    asynchronous: true
                    fillMode: Image.PreserveAspectCrop
                    Accessible.ignored: true
                }
            }

            Text {
                anchors.centerIn: parent
                visible: !root.hasAfter || afterImage.status === Image.Error
                width: Math.max(0, parent.width - Metrics.spacing2xl)
                text: root.hasAfter ? qsTr("PREVIEW IMAGE UNAVAILABLE") : qsTr("NO PREVIEW IMAGE")
                color: Colors.mutedForeground
                font: Theme.fontBody
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.Wrap
                textFormat: Text.PlainText
                Accessible.ignored: true
            }

            Rectangle {
                anchors.left: parent.left
                anchors.bottom: parent.bottom
                anchors.margins: Metrics.spacingSm
                visible: root.hasBefore && beforeImage.status === Image.Ready && root.value > 15 && width > 0
                width: Math.max(0, Math.min(beforeText.implicitWidth + Metrics.spacingMd, root.dividerPosition - 2 * Metrics.spacingSm))
                height: Metrics.controlHeightXs
                radius: Metrics.radiusSm
                color: Colors.background

                Text {
                    id: beforeText

                    anchors.centerIn: parent
                    width: Math.max(0, parent.width - Metrics.spacingMd)
                    text: root.beforeLabel
                    color: Colors.foreground
                    font: Theme.fontSmall
                    elide: Text.ElideRight
                    textFormat: Text.PlainText
                    Accessible.ignored: true
                }
            }

            Rectangle {
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                anchors.margins: Metrics.spacingSm
                visible: root.hasAfter && afterImage.status === Image.Ready && root.value < 85 && width > 0
                width: Math.max(0, Math.min(afterText.implicitWidth + Metrics.spacingMd, parent.width - root.dividerPosition - 2 * Metrics.spacingSm))
                height: Metrics.controlHeightXs
                radius: Metrics.radiusSm
                color: Colors.background

                Text {
                    id: afterText

                    anchors.centerIn: parent
                    width: Math.max(0, parent.width - Metrics.spacingMd)
                    text: root.afterLabel
                    color: Colors.foreground
                    font: Theme.fontSmall
                    elide: Text.ElideRight
                    textFormat: Text.PlainText
                    Accessible.ignored: true
                }
            }
        }

        MouseArea {
            id: comparisonMouseArea

            anchors.fill: parent
            preventStealing: true
            cursorShape: Qt.SizeHorCursor
            Accessible.ignored: true
            onPressed: function(mouse) {
                root.forceActiveFocus()
                root.setPosition(mouse.x)
                mouse.accepted = true
            }
            onPositionChanged: function(mouse) {
                if (pressed)
                    root.setPosition(mouse.x)
            }
        }
    }

    handle: Item {
        x: root.visualPosition * (root.availableWidth - width)
        y: 0
        width: Platform.mobile ? Metrics.minimumTouchTarget : Metrics.controlHeightMd
        height: root.availableHeight

        Rectangle {
            anchors.horizontalCenter: parent.horizontalCenter
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            width: Metrics.borderWidthStrong
            color: Colors.foreground
        }

        Rectangle {
            anchors.centerIn: parent
            width: Metrics.controlHeightSm
            height: Metrics.controlHeightSm
            radius: Metrics.radiusFull
            color: Colors.background
            border.width: root.pressed || comparisonMouseArea.pressed || root.activeFocus ? Metrics.borderWidthStrong : Metrics.borderWidth
            border.color: Colors.foreground

            Text {
                anchors.centerIn: parent
                text: "↔"
                color: Colors.mutedForeground
                font: Theme.fontBody
                Accessible.ignored: true
                textFormat: Text.PlainText
            }
        }
    }
}
