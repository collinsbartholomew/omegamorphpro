import QtQuick
import OmegaMorph

/**
 * Honeycomb - the signature Obsidian Hex texture: a static flat-top hex field
 * painted once per geometry change on a Canvas (motion is banned project-wide,
 * so the pattern is pure geometry, no animation; all shading is painted in the
 * canvas, never a QML gradient element).
 *
 * Depth layers (parity with apps/livemorph/qml/components/Honeycomb.qml):
 *  - dual scale: a second, larger hex lattice (cellSize2) sits under the main
 *    one at lower alpha
 *  - radial fade: main cells dim quadratically with distance from the focus
 *  - sparkle: deterministic sparse filled cells
 *  - emphasis lattice: 1-in-N cells get a heavier stroke
 *  - constellation: 1-in-N cells get a bright fill + strong outline
 *  - highlightCells: "col,row" list rendered as filled cells with a strong
 *    outline (bind to real state, e.g. the selected catalog index)
 *  - featureHex: large hex outline frame at the focus point
 *  - depth: 1-in-N cells get an extruded prism (depthEvery/depthAlpha)
 *  - circuits: Manhattan circuit traces through 1-in-N cells
 *    (circuitEvery/circuitNodes)
 *
 * Usage: Honeycomb { anchors.fill: parent; cellSize: Theme.honeycombCellLg; fadeRadius: 900; cellSize2: 90 }
 */
Item {
    id: root

    property int cellSize: Theme.honeycombCell
    property color lineColor: Colors.honeycombLine
    property color lineColorStrong: Colors.honeycombLineStrong
    property real lineWidth: Theme.honeycombLineWidth
    property color fillColor: Colors.transparent
    property var highlightCells: []
    property color highlightFill: Colors.honeycombCell
    property real highlightAlpha: 0.16
    // Spotlight focus (item coords, -1 = center) + radius
    property real focusX: -1
    property real focusY: -1
    property real fadeRadius: 0
    // Secondary larger lattice (0 = off), its own alpha multiplier
    property int cellSize2: 0
    property real cellSize2Alpha: 0.5
    // Sparkle / emphasis / constellation rates (0 = off)
    property int sparkleEvery: 29
    property real sparkleAlpha: 0.05
    property int emphasisEvery: 7
    property int constellationEvery: 53
    property real constellationAlpha: 0.2
    // Feature hex frame at the focus
    property real featureHex: 0
    property real featureHexAlpha: 0.6
    // Extruded prism cells and circuit traces
    property int depthEvery: 0
    property int circuitEvery: 0
    property real depthAlpha: 0.12
    property var circuitNodes: []

    onCellSizeChanged: canvas.requestPaint()
    onLineColorChanged: canvas.requestPaint()
    onLineColorStrongChanged: canvas.requestPaint()
    onLineWidthChanged: canvas.requestPaint()
    onFillColorChanged: canvas.requestPaint()
    onHighlightCellsChanged: canvas.requestPaint()
    onHighlightFillChanged: canvas.requestPaint()
    onHighlightAlphaChanged: canvas.requestPaint()
    onFocusXChanged: canvas.requestPaint()
    onFocusYChanged: canvas.requestPaint()
    onFadeRadiusChanged: canvas.requestPaint()
    onCellSize2Changed: canvas.requestPaint()
    onCellSize2AlphaChanged: canvas.requestPaint()
    onSparkleEveryChanged: canvas.requestPaint()
    onSparkleAlphaChanged: canvas.requestPaint()
    onEmphasisEveryChanged: canvas.requestPaint()
    onConstellationEveryChanged: canvas.requestPaint()
    onConstellationAlphaChanged: canvas.requestPaint()
    onFeatureHexChanged: canvas.requestPaint()
    onFeatureHexAlphaChanged: canvas.requestPaint()
    onDepthEveryChanged: canvas.requestPaint()
    onCircuitEveryChanged: canvas.requestPaint()
    onDepthAlphaChanged: canvas.requestPaint()

    function cellAlpha(cx, cy, fx, fy, fade) {
        if (!fade)
            return 1
        var dx = cx - fx
        var dy = cy - fy
        var d2 = dx * dx + dy * dy
        var r = root.fadeRadius
        if (d2 >= r * r)
            return 0
        var t = d2 / (r * r)
        return Math.max(0, 1 - t) * Math.max(0, 1 - t)
    }

    Canvas {
        id: canvas
        anchors.fill: parent

        function hexPath(ctx, cx, cy, s) {
            ctx.beginPath()
            for (var i = 0; i < 6; i++) {
                var a = Math.PI / 180 * (60 * i)
                var x = cx + s * Math.cos(a)
                var y = cy + s * Math.sin(a)
                if (i === 0)
                    ctx.moveTo(x, y)
                else
                    ctx.lineTo(x, y)
            }
            ctx.closePath()
        }

        function paintPrism(ctx, cx, cy, s, alpha) {
            var depth = s * 0.24
            var rightX = cx + s
            var rightY = cy
            var lowerRightX = cx + s * 0.5
            var lowerRightY = cy + Math.sqrt(3) * s * 0.5
            var lowerLeftX = cx - s * 0.5
            var lowerLeftY = lowerRightY
            ctx.beginPath()
            ctx.moveTo(rightX, rightY)
            ctx.lineTo(lowerRightX, lowerRightY)
            ctx.lineTo(lowerRightX, lowerRightY + depth)
            ctx.lineTo(rightX, rightY + depth)
            ctx.closePath()
            ctx.fillStyle = Qt.rgba(Colors.black.r, Colors.black.g, Colors.black.b, 0.7 * alpha)
            ctx.fill()
            ctx.beginPath()
            ctx.moveTo(lowerRightX, lowerRightY)
            ctx.lineTo(lowerLeftX, lowerLeftY)
            ctx.lineTo(lowerLeftX, lowerLeftY + depth)
            ctx.lineTo(lowerRightX, lowerRightY + depth)
            ctx.closePath()
            ctx.fillStyle = Qt.rgba(root.lineColorStrong.r, root.lineColorStrong.g, root.lineColorStrong.b, root.depthAlpha * alpha)
            ctx.fill()
            canvas.hexPath(ctx, cx, cy, s - root.lineWidth / 2)
            ctx.fillStyle = Qt.rgba(root.lineColorStrong.r, root.lineColorStrong.g, root.lineColorStrong.b, root.depthAlpha * 0.45 * alpha)
            ctx.fill()
        }

        function paintCircuits(ctx, nodes) {
            if (nodes.length < 2)
                return
            ctx.strokeStyle = root.lineColorStrong
            ctx.lineWidth = root.lineWidth
            ctx.globalAlpha = 0.34
            for (var i = 0; i + 1 < nodes.length; i += 2) {
                var a = nodes[i]
                var b = nodes[i + 1]
                ctx.beginPath()
                ctx.moveTo(a.x, a.y)
                ctx.lineTo(b.x, a.y)
                ctx.lineTo(b.x, b.y)
                ctx.stroke()
            }
            ctx.globalAlpha = 1
        }

        function paintGrid(ctx, size, alphaScale, fx, fy, fade, isPrimary, hl, circuitCollector) {
            var s = size / 2
            var hStep = 1.5 * s
            var vStep = Math.sqrt(3) * s
            var cols = Math.ceil(width / hStep) + 2
            var rows = Math.ceil(height / vStep) + 2
            ctx.lineWidth = root.lineWidth
            for (var c = -1; c < cols; c++) {
                for (var r = -1; r < rows; r++) {
                    var cx = c * hStep
                    var cy = r * vStep + (Math.abs(c % 2) === 1 ? vStep / 2 : 0)
                    var alpha = root.cellAlpha(cx, cy, fx, fy, fade) * alphaScale
                    if (alpha < 0.03)
                        continue
                    var key = c + "," + r
                    var hot = isPrimary && hl[key] === true
                    var hash = Math.abs(c * 31 + r * 17)
                    var dimensional = isPrimary && root.depthEvery > 0 && hash % root.depthEvery === 0
                    if (dimensional)
                        canvas.paintPrism(ctx, cx, cy, s - root.lineWidth / 2, alpha)
                    if (circuitCollector !== null && isPrimary && root.circuitEvery > 0 && hash % root.circuitEvery === 0)
                        circuitCollector.push({ x: cx, y: cy })

                    canvas.hexPath(ctx, cx, cy, s - root.lineWidth / 2)

                    if (hot) {
                        ctx.fillStyle = Qt.rgba(root.highlightFill.r, root.highlightFill.g, root.highlightFill.b, root.highlightAlpha)
                        ctx.fill()
                    } else if (isPrimary && root.constellationEvery > 0 && hash % root.constellationEvery === 0) {
                        ctx.fillStyle = Qt.rgba(root.lineColorStrong.r, root.lineColorStrong.g, root.lineColorStrong.b, root.constellationAlpha * alpha)
                        ctx.fill()
                    } else if (isPrimary && root.fillColor !== Colors.transparent) {
                        ctx.fillStyle = root.fillColor
                        ctx.fill()
                    } else if (isPrimary && root.sparkleEvery > 0 && hash % root.sparkleEvery === 0) {
                        ctx.fillStyle = Qt.rgba(root.lineColor.r, root.lineColor.g, root.lineColor.b, root.sparkleAlpha * alpha)
                        ctx.fill()
                    }

                    var emphasized = isPrimary && root.emphasisEvery > 0
                                     && Math.abs(c * 13 + r * 29) % root.emphasisEvery === 0
                    var star = isPrimary && root.constellationEvery > 0 && hash % root.constellationEvery === 0
                    if (hot || star) {
                        ctx.strokeStyle = root.lineColorStrong
                        ctx.globalAlpha = Math.min(1, alpha * (hot ? 1.4 : 1.2))
                        ctx.lineWidth = root.lineWidth * 1.5
                    } else if (emphasized) {
                        ctx.strokeStyle = root.lineColor
                        ctx.globalAlpha = Math.min(1, alpha * 1.6)
                        ctx.lineWidth = root.lineWidth * 1.6
                    } else {
                        ctx.strokeStyle = root.lineColor
                        ctx.globalAlpha = alpha
                        ctx.lineWidth = root.lineWidth
                    }
                    ctx.stroke()
                    ctx.globalAlpha = 1
                    ctx.lineWidth = root.lineWidth
                }
            }
        }

        onPaint: {
            var ctx = getContext("2d")
            ctx.reset()
            if (width <= 0 || height <= 0 || root.cellSize <= 0)
                return

            var hl = {}
            for (var i = 0; i < root.highlightCells.length; i++) {
                var parts = String(root.highlightCells[i]).split(",")
                hl[parts[0] + "," + parts[1]] = true
            }

            var fx = root.focusX >= 0 ? root.focusX : width / 2
            var fy = root.focusY >= 0 ? root.focusY : height / 2
            var fade = root.fadeRadius > 0

            // Secondary large lattice (under everything)
            if (root.cellSize2 > 0)
                canvas.paintGrid(ctx, root.cellSize2, root.cellSize2Alpha, fx, fy, fade, false, hl, null)

            // Feature hex frame at the focus
            if (root.featureHex > 0) {
                canvas.hexPath(ctx, fx, fy, root.featureHex / 2)
                ctx.strokeStyle = root.lineColorStrong
                ctx.globalAlpha = root.featureHexAlpha
                ctx.lineWidth = root.lineWidth * 1.5
                ctx.stroke()
                ctx.globalAlpha = 1
                ctx.lineWidth = root.lineWidth
            }

            // Primary lattice with spotlight fade + sparkle + emphasis +
            // constellation, then the circuit traces collected during paint.
            var circuitNodes = []
            canvas.paintGrid(ctx, root.cellSize, 1.0, fx, fy, fade, true, hl, circuitNodes)
            root.circuitNodes = circuitNodes
            canvas.paintCircuits(ctx, circuitNodes)
        }

        Component.onCompleted: Qt.callLater(requestPaint)
        onVisibleChanged: Qt.callLater(requestPaint)
        onWidthChanged: requestPaint()
        onHeightChanged: requestPaint()

        Timer {
            interval: 50
            repeat: false
            running: true
            onTriggered: canvas.requestPaint()
        }
    }
}