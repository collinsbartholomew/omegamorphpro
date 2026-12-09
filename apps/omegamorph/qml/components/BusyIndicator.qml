import OmegaMorph
import QtQuick
import QtQuick.Layouts

Item {
    id: root

    property bool running: true
    property real size: Metrics.iconXl
    property real strokeWidth: Metrics.iconStrokeStrong
    property color color: Colors.mutedForeground
    property color trackColor: Colors.border
    property color textColor: Colors.mutedForeground
    property string text: ""
    property bool showText: text.length > 0
    property real progress: -1

    implicitWidth: layout.implicitWidth
    implicitHeight: layout.implicitHeight
    width: implicitWidth
    height: implicitHeight
    clip: true

    Accessible.role: Accessible.ProgressBar
    Accessible.name: text.length > 0 ? text : qsTr("Loading")
    Accessible.description: progress >= 0 ? qsTr("%1% complete").arg(Math.round(Math.max(0, Math.min(1, progress)) * 100)) : ""
    Accessible.focusable: false

    RowLayout {
        id: layout

        anchors.centerIn: parent
        width: parent.width
        spacing: root.showText ? Metrics.spacingSm : 0

        Canvas {
            id: ring

            Layout.preferredWidth: Math.max(0, root.size)
            Layout.preferredHeight: Math.max(0, root.size)
            Layout.alignment: root.showText ? Qt.AlignVCenter : Qt.AlignCenter
            antialiasing: true
            opacity: root.running ? 1 : Theme.disabledOpacity
            Accessible.ignored: true

            onPaint: {
                var context = getContext("2d")
                context.reset()
                var lineWidth = Math.max(Metrics.borderWidth, Math.min(root.strokeWidth, Math.min(width, height) / 2))
                var radius = Math.max(0, (Math.min(width, height) - lineWidth) / 2)
                if (radius <= 0)
                    return
                var centerX = width / 2
                var centerY = height / 2
                context.lineWidth = lineWidth
                context.lineCap = "round"
                context.strokeStyle = root.trackColor
                context.beginPath()
                context.arc(centerX, centerY, radius, 0, Math.PI * 2)
                context.stroke()
                var fraction = root.progress >= 0 ? Math.max(0, Math.min(1, root.progress)) : 1 / 4
                context.strokeStyle = root.color
                context.beginPath()
                context.arc(centerX, centerY, radius, -Math.PI / 2, -Math.PI / 2 + Math.PI * 2 * fraction)
                context.stroke()
            }
        }

        Text {
            Layout.fillWidth: true
            Layout.alignment: Qt.AlignVCenter
            visible: root.showText
            text: root.text
            color: root.textColor
            font: Theme.fontSmall
            wrapMode: Text.Wrap
            textFormat: Text.PlainText
            Accessible.ignored: true
        }
    }

    onSizeChanged: ring.requestPaint()
    onStrokeWidthChanged: ring.requestPaint()
    onColorChanged: ring.requestPaint()
    onTrackColorChanged: ring.requestPaint()
    onProgressChanged: ring.requestPaint()
    onRunningChanged: ring.requestPaint()
    Component.onCompleted: ring.requestPaint()
}
