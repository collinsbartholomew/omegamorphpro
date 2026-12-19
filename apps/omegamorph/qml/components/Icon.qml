import QtQuick
import QtQuick.Shapes
import OmegaMorph

Item {
    id: root

    property string name: "circle"
    property int size: 18
    property color color: Colors.foreground
    property real strokeWidth: emphasis ? Metrics.iconStrokeStrong : Metrics.iconStroke
    property bool emphasis: false
    property bool filled: false

    width: size
    height: size

    Accessible.ignored: true

    readonly property var paths: ({
        "home": "M3 9l9-7 9 7v11a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z M9 22V12h6v10",
        "studio": "m12.296 3.464 3.02 3.956 M20.2 6 3 11l-.9-2.4c-.3-1.1.3-2.2 1.3-2.5l13.5-4c1.1-.3 2.2.3 2.5 1.3z M3 11h18v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z m6.18 5.276 3.1 3.899",
        "models": "M12 8V4H8 M12 4h4 M5 8a2 2 0 0 1 2-2h10a2 2 0 0 1 2 2v10a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2z M9 11h.01 M15 11h.01 M9 15h6",
        "variants": "M12 2L2 7l10 5 10-5-10-5z M2 17l10 5 10-5 M2 12l10 5 10-5",
        "keys": "M2.586 17.414A2 2 0 0 0 2 18.828V21a1 1 0 0 0 1 1h3a1 1 0 0 0 1-1v-1a1 1 0 0 1 1-1h1a1 1 0 0 0 1-1v-1a1 1 0 0 1 1-1h.172a2 2 0 0 0 1.414-.586l.814-.814a6.5 6.5 0 1 0-4-4z M16 7.5a0.5 0.5 0 1 0 1 0a0.5 0.5 0 1 0 -1 0z",
        "usage": "M12 14l4-4 M3.34 19a10 10 0 1 1 17.32 0",
        "billing": "M4 5h16a2 2 0 0 1 2 2v10a2 2 0 0 1 -2 2h-16a2 2 0 0 1 -2 -2z M2 10L22 10 M6 14h2",
        "docs": "M6 22a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h8a2.4 2.4 0 0 1 1.704.706l3.588 3.588A2.4 2.4 0 0 1 20 8v12a2 2 0 0 1-2 2z M14 2v5a1 1 0 0 0 1 1h5 M10 9H8 M16 13H8 M16 17H8",
        "contact": "m22 7-8.991 5.727a2 2 0 0 1-2.009 0L2 7 M4 4h16a2 2 0 0 1 2 2v12a2 2 0 0 1 -2 2h-16a2 2 0 0 1 -2 -2z",
        "sidebar": "M5 3h14a2 2 0 0 1 2 2v14a2 2 0 0 1 -2 2h-14a2 2 0 0 1 -2 -2z M9 3v18",
        "play": "M5 5a2 2 0 0 1 3.008-1.728l11.997 6.998a2 2 0 0 1 .003 3.458l-12 7A2 2 0 0 1 5 19z",
        "pause": "M6 3h3a1 1 0 0 1 1 1v16a1 1 0 0 1-1 1H6a1 1 0 0 1-1-1V4a1 1 0 0 1 1-1z M15 3h3a1 1 0 0 1 1 1v16a1 1 0 0 1-1 1h-3a1 1 0 0 1-1-1V4a1 1 0 0 1 1-1z",
        "camera": "M13.997 4a2 2 0 0 1 1.76 1.05l.486.9A2 2 0 0 0 18.003 7H20a2 2 0 0 1 2 2v9a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2V9a2 2 0 0 1 2-2h1.997a2 2 0 0 0 1.759-1.048l.489-.904A2 2 0 0 1 10.004 4z M9 13a3 3 0 1 0 6 0a3 3 0 1 0 -6 0z",
        "upload": "M12 3v12 M17 8l-5-5-5 5 M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4",
        "stop": "M5 3h14a2 2 0 0 1 2 2v14a2 2 0 0 1 -2 2h-14a2 2 0 0 1 -2 -2z",
        "expand": "M15 15 21 21 M15 9 21 3 M21 16v5h-5 M21 8V3h-5 M3 16v5h5 M9 15 3 21 M3 8V3h5 M9 9 3 3",
        "download": "M12 15V3 M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4 M7 10l5 5 5-5",
        "send": "m22 2-7 20-4-9-9-4Z M22 2 11 13",
        "image": "M5 3h14a2 2 0 0 1 2 2v14a2 2 0 0 1 -2 2h-14a2 2 0 0 1 -2 -2z M7 9a2 2 0 1 0 4 0a2 2 0 1 0 -4 0z M21 15l-3.086-3.086a2 2 0 0 0-2.828 0L6 21",
        "folder": "M4 20h16a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.93a2 2 0 0 1-1.66-.9l-.82-1.2A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13c0 1.1.9 2 2 2z",
        "search": "m21 21-4.34-4.34 M3 11a8 8 0 1 0 16 0a8 8 0 1 0 -16 0z",
        "check": "M20 6 9 17l-5-5",
        "close": "M18 6 6 18 M6 6 18 18",
        "warning": "m21.73 18-8-14a2 2 0 0 0-3.48 0l-8 14A2 2 0 0 0 4 21h16a2 2 0 0 0 1.73-3 M12 9v4 M12 17h.01",
        "sparkle": "M12 3l1.8 5.2L19 10l-5.2 1.8L12 17l-1.8-5.2L5 10l5.2-1.8z M19 17l.9 2.1L22 20l-2.1.9L19 23l-.9-2.1L16 20l2.1-.9z",
        "menu": "M4 6h16 M4 12h16 M4 18h16",
        "back": "m12 19-7-7 7-7 M19 12H5",
        "forward": "M12 19 19 12 12 5 M5 12H19",
        "account": "M19 21v-2a4 4 0 0 0-4-4H9a4 4 0 0 0-4 4v2 M8 7a4 4 0 1 0 8 0a4 4 0 1 0 -8 0z",
        "circle": "M2 12a10 10 0 1 0 20 0a10 10 0 1 0 -20 0z"
    })

    // Bracket lookup alone also resolves Object.prototype members, so only own
    // string values are accepted as SVG path data.
    function pathFor(iconName, pathTable) {
        if (!pathTable)
            return ""
        const ownsPath = Object.prototype.hasOwnProperty.call(pathTable, iconName)
        const candidate = ownsPath ? pathTable[iconName] : undefined
        if (typeof candidate === "string")
            return candidate
        if (iconName.length > 0)
            console.warn("Icon: unknown icon name '" + iconName + "' — falling back to 'circle'")
        const ownsCircle = Object.prototype.hasOwnProperty.call(pathTable, "circle")
        const circle = ownsCircle ? pathTable["circle"] : undefined
        return typeof circle === "string" ? circle : ""
    }

    readonly property string resolvedPath:
        (typeof pathFor === "function")
            ? pathFor(root.name.length > 0 ? root.name : "circle", root.paths)
            : ""

    Shape {
        anchors.fill: parent
        Accessible.ignored: true
        transform: Scale {
            origin.x: 0
            origin.y: 0
            xScale: root.size / 24
            yScale: root.size / 24
        }

        ShapePath {
            strokeColor: root.color
            fillColor: root.filled ? root.color : Colors.transparent
            // The Shape is scaled by size/24 below; compensate so the visual
            // stroke stays at root.strokeWidth px at any icon size.
            strokeWidth: root.size > 0 ? root.strokeWidth * 24 / root.size : root.strokeWidth
            capStyle: ShapePath.RoundCap
            joinStyle: ShapePath.RoundJoin
            PathSvg {
                path: root.resolvedPath
            }
        }
    }
}