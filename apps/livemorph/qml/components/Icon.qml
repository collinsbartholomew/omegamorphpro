import QtQuick
import QtQuick.Shapes
import LiveMorph

/**
 * Icon — lightweight vector icons drawn natively via ShapePath/PathSvg.
 * No Canvas repaint and no hand-rolled path approximation; full SVG path
 * fidelity (curves + arcs included) and GPU-friendly caching.
 * Usage: Icon { name: "camera"; size: 18; color: Colors.accent }
 */
Item {
    id: root
    property string name: "circle"
    property int size: 18
    property color color: Colors.textPrimary
    property real strokeWidth: emphasis ? Theme.iconStrokeEmphasis : Theme.iconStroke
    property bool emphasis: false // Electron: dismiss/confirm icons use stroke 2.5
    property bool filled: false   // Electron: filled ? currentColor : none
    width: size
    height: size

    // Path data table (24x24 viewBox)
    readonly property var paths: ({
        "camera": "M14.5 4h-5L7 7H4a2 2 0 0 0-2 2v9a2 2 0 0 0 2 2h16a2 2 0 0 0 2-2V9a2 2 0 0 0-2-2h-3l-2.5-3z M12 17a4 4 0 1 0 0-8 4 4 0 0 0 0 8z",
        "video": "M16 13l5.223 3.482a.5.5 0 0 0 .777-.416V7.934a.5.5 0 0 0-.777-.416L16 11 M2 8a2 2 0 0 1 2-2h10a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2z",
        "mic": "M12 2a3 3 0 0 0-3 3v7a3 3 0 0 0 6 0V5a3 3 0 0 0-3-3z M19 10v2a7 7 0 0 1-14 0v-2 M12 19v3 M8 22h8",
        "settings": "M12.22 2h-.44a2 2 0 0 0-2 2v.18a2 2 0 0 1-1 1.73l-.43.25a2 2 0 0 1-2 0l-.15-.08a2 2 0 0 0-2.73.73l-.22.38a2 2 0 0 0 .73 2.73l.15.1a2 2 0 0 1 1 1.72v.51a2 2 0 0 1-1 1.74l-.15.09a2 2 0 0 0-.73 2.73l.22.38a2 2 0 0 0 2.73.73l.15-.08a2 2 0 0 1 2 0l.43.25a2 2 0 0 1 1 1.73V20a2 2 0 0 0 2 2h.44a2 2 0 0 0 2-2v-.18a2 2 0 0 1 1-1.73l.43-.25a2 2 0 0 1 2 0l.15.08a2 2 0 0 0 2.73-.73l.22-.39a2 2 0 0 0-.73-2.73l-.15-.08a2 2 0 0 1-1-1.74v-.5a2 2 0 0 1 1-1.74l.15-.09a2 2 0 0 0 .73-2.73l-.22-.38a2 2 0 0 0-2.73-.73l-.15.08a2 2 0 0 1-2 0l-.43-.25a2 2 0 0 1-1-1.73V4a2 2 0 0 0-2-2z M12 15a3 3 0 1 0 0-6 3 3 0 0 0 0 6z",
        "user": "M19 21v-2a4 4 0 0 0-4-4H9a4 4 0 0 0-4 4v2 M12 11a4 4 0 1 0 0-8 4 4 0 0 0 0 8z",
        "credit-card": "M2 9v10a2 2 0 0 0 2 2h16a2 2 0 0 0 2-2V9 M2 9V5a2 2 0 0 1 2-2h16a2 2 0 0 1 2 2v4 M2 9h20 M6 14h4",
        "message-circle": "M7.9 20A9 9 0 1 0 4 16.1L2 22Z M8 12h.01 M12 12h.01 M16 12h.01",
        "messages-square": "M14 9V5a3 3 0 0 0-3-3l-4 9v11h11.28a2 2 0 0 0 2-1.7l1.38-9a2 2 0 0 0-2-2.3zM7 22H4a2 2 0 0 1-2-2v-7a2 2 0 0 1 2-2h3",
        "circle-dot": "M12 22a10 10 0 1 0 0-20 10 10 0 0 0 0 20z M12 13a1 1 0 1 0 0-2 1 1 0 0 0 0 2z",
        "sliders-horizontal": "M21 4h-7 M10 4H3 M21 12h-9 M8 12H3 M21 20h-5 M12 20H3 M14 2v4 M8 10v4 M16 18v4",
        "rotate-ccw": "M3 12a9 9 0 1 0 9-9 9.75 9.75 0 0 0-6.74 2.74L3 8 M3 3v5h5",
        "send": "m22 2-7 20-4-9-9-4Z M22 2 11 13",
        "undo-2": "M9 14 4 9l5-5 M4 9h10.5a5.5 5.5 0 0 1 0 11H11",
        "bell": "M6 8a6 6 0 0 1 12 0c0 7 3 9 3 9H3s3-2 3-9 M10.3 21a1.94 1.94 0 0 0 3.4 0",
        "help-circle": "M12 22c5.523 0 10-4.477 10-10S17.523 2 12 2 2 6.477 2 12s4.477 10 10 10z M9.09 9a3 3 0 0 1 5.83 1c0 2-3 3-3 3 M12 17h.01",
        "play": "M5 3l14 9-14 9V3z",
        "square": "M3 3h18v18H3z",
        "circle": "M12 22c5.523 0 10-4.477 10-10S17.523 2 12 2 2 6.477 2 12s4.477 10 10 10z",
        "x": "M18 6L6 18 M6 6l12 12",
        "check": "M20 6L9 17l-5-5",
        "check-circle": "M12 22c5.523 0 10-4.477 10-10S17.523 2 12 2 2 6.477 2 12s4.477 10 10 10z M9 12l2 2 4-4",
        "x-circle": "M12 22c5.523 0 10-4.477 10-10S17.523 2 12 2 2 6.477 2 12s4.477 10 10 10z M15 9l-6 6 M9 9l6 6",
        "alert-circle": "M12 22c5.523 0 10-4.477 10-10S17.523 2 12 2 2 6.477 2 12s4.477 10 10 10z M12 8v4 M12 16h.01",
        "chevron-down": "M6 9l6 6 6-6",
        "chevron-right": "M9 18l6-6-6-6",
        "chevron-left": "M15 18l-6-6 6-6",
        "plus": "M12 5v14 M5 12h14",
        "minus": "M5 12h14",
        "window-minimize": "M5 12h14",
        "window-maximize": "M5 5h14v14H5z",
        "search": "M11 19a8 8 0 1 0 0-16 8 8 0 0 0 0 16z M21 21l-4.3-4.3",
        "lock": "M7 11V7a5 5 0 0 1 10 0v4 M3 11h18v11a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z",
        "unlock": "M7 11V7a5 5 0 0 1 9.9-1 M3 11h18v11a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z",
        "monitor": "M2 5a2 2 0 0 1 2-2h16a2 2 0 0 1 2 2v10a2 2 0 0 1-2 2H4a2 2 0 0 1-2-2z M8 21h8 M12 17v4",
        "cast": "M2 16.1A5 5 0 0 1 5.9 20M2 12.05A9 9 0 0 1 9.95 20M2 8V6a2 2 0 0 1 2-2h16a2 2 0 0 1 2 2v12a2 2 0 0 1-2 2h-6 M2 20h.01",
        "radio": "M4.9 19.1C1 15.2 1 8.8 4.9 4.9 M19.1 4.9C23 8.8 23 15.2 19.1 19.1 M9 12a3 3 0 1 0 6 0 3 3 0 0 0-6 0z",
        "wifi": "M5 12.55a11 11 0 0 1 14.08 0 M1.42 9a16 16 0 0 1 21.16 0 M8.53 16.11a6 6 0 0 1 6.95 0 M12 20h.01",
        "download": "M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4 M7 10l5 5 5-5 M12 15V3",
        "upload": "M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4 M17 8l-5-5-5 5 M12 3v12",
        "folder": "M4 20h16a2 2 0 0 0 2-2V8a2 2 0 0 0-2-2h-7.93a2 2 0 0 1-1.66-.9l-.82-1.2A2 2 0 0 0 7.93 3H4a2 2 0 0 0-2 2v13c0 1.1.9 2 2 2z",
        "folder-open": "M6 14l1.5-2.9A2 2 0 0 1 9.24 10H20a2 2 0 0 1 1.94 2.5l-1.54 6a2 2 0 0 1-1.95 1.5H4a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h3.9a2 2 0 0 1 1.69.9l.81 1.2a2 2 0 0 0 1.67.9H18a2 2 0 0 1 2 2v2",
        "external-link": "M18 13v6a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2h6 M15 3h6v6 M10 14L21 3",
        "copy": "M16 4h2a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2h2 M9 2h6a1 1 0 0 1 1 1v1H8V3a1 1 0 0 1 1-1z",
        "trash": "M3 6h18 M19 6v14a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2V6 M8 6V4a2 2 0 0 1 2-2h4a2 2 0 0 1 2 2v2",
        "trash-2": "M3 6h18 M19 6v14a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2V6 M8 6V4a2 2 0 0 1 2-2h4a2 2 0 0 1 2 2v2 M10 11v6 M14 11v6",
        "edit": "M17 3a2.85 2.83 0 1 1 4 4L7.5 20.5 2 22l1.5-5.5Z",
        "star": "M12 2l3.09 6.26L22 9.27l-5 4.87 1.18 6.88L12 17.77l-6.18 3.25L7 14.14 2 9.27l6.91-1.01L12 2z",
        "heart": "M19 14c1.49-1.46 3-3.21 3-5.34C22 6.24 19.76 4 16.5 4c-1.44 0-2.83.59-3.75 1.6C11.83 4.59 10.44 4 9 4 5.24 4 3 6.24 3 8.66c0 2.13 1.51 3.88 3 5.34l7 6.92z",
        "zap": "M13 2L3 14h9l-1 8 10-12h-9l1-8z",
        "refresh": "M3 12a9 9 0 0 1 9-9 9.75 9.75 0 0 1 6.74 2.74L21 8 M21 3v5h-5 M21 12a9 9 0 0 1-9 9 9.75 9.75 0 0 1-6.74-2.74L3 16 M8 16H3v5",
        "info": "M12 22c5.523 0 10-4.477 10-10S17.523 2 12 2 2 6.477 2 12s4.477 10 10 10z M12 16v-4 M12 8h.01",
        "alert": "M10.29 3.86L1.82 18a2 2 0 0 0 1.71 3h16.94a2 2 0 0 0 1.71-3L13.71 3.86a2 2 0 0 0-3.42 0z M12 9v4 M12 17h.01",
        "gift": "M20 12v10H4V12 M2 7h20v5H2z M12 22V7 M12 7H7.5a2.5 2.5 0 0 1 0-5C11 2 12 7 12 7z M12 7h4.5a2.5 2.5 0 0 0 0-5C13 2 12 7 12 7z",
        "image": "M5 3h14a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2z M9 9a2 2 0 1 0 0-4 2 2 0 0 0 0 4z M21 15l-3.086-3.086a2 2 0 0 0-2.828 0L6 21",
        "layers": "M12 2L2 7l10 5 10-5-10-5z M2 17l10 5 10-5 M2 12l10 5 10-5",
        "grid": "M3 3h7v7H3z M14 3h7v7h-7z M14 14h7v7h-7z M3 14h7v7H3z",
        "list": "M8 6h13 M8 12h13 M8 18h13 M3 6h.01 M3 12h.01 M3 18h.01",
        "menu": "M4 6h16 M4 12h16 M4 18h16",
        "more-horizontal": "M12 12h.01 M19 12h.01 M5 12h.01",
        "more-vertical": "M12 12h.01 M12 5h.01 M12 19h.01",
        "eye": "M2 12s3-7 10-7 10 7 10 7-3 7-10 7-10-7-10-7z M12 15a3 3 0 1 0 0-6 3 3 0 0 0 0 6z",
        "eye-off": "M9.88 9.88a3 3 0 1 0 4.24 4.24 M10.73 5.08A10.43 10.43 0 0 1 12 5c7 0 10 7 10 7a13.16 13.16 0 0 1-1.67 2.68 M6.61 6.61A13.526 13.526 0 0 0 2 12s3 7 10 7a9.74 9.74 0 0 0 5.39-1.61 M2 2l20 20",
        "flip": "M12 3v18 M4 7l4-4 4 4 M16 17l4 4 4-4",
        "maximize": "M8 3H5a2 2 0 0 0-2 2v3 M21 8V5a2 2 0 0 0-2-2h-3 M3 16v3a2 2 0 0 0 2 2h3 M16 21h3a2 2 0 0 0 2-2v-3",
        "minimize": "M8 3v3a2 2 0 0 1-2 2H3 M21 8h-3a2 2 0 0 1-2-2V3 M3 16h3a2 2 0 0 1 2 2v3 M16 21v-3a2 2 0 0 1 2-2h3",
        "record": "M12 22c5.523 0 10-4.477 10-10S17.523 2 12 2 2 6.477 2 12s4.477 10 10 10z",
        "stop": "M5 5h14v14H5z",
        "sparkles": "M12 3l1.5 4.5L18 9l-4.5 1.5L12 15l-1.5-4.5L6 9l4.5-1.5L12 3z M19 14l.75 2.25L22 17l-2.25.75L19 20l-.75-2.25L16 17l2.25-.75L19 14z M5 16l.5 1.5L7 18l-1.5.5L5 20l-.5-1.5L3 18l1.5-.5L5 16z",
        "sparkle": "M12 3l1.5 4.5L18 9l-4.5 1.5L12 15l-1.5-4.5L6 9l4.5-1.5L12 3z",
        "wand": "M15 4V2 M15 16v-2 M8 9h2 M20 9h2 M17.8 11.8l1.4 1.4 M17.8 6.2l1.4-1.4 M11.8 6.2l-1.4-1.4 M6 22l8-8 M11 13l3 3",
        "gauge": "M12 14l4-4 M3.34 19a10 10 0 1 1 17.32 0",
        "clock": "M12 22c5.523 0 10-4.477 10-10S17.523 2 12 2 2 6.477 2 12s4.477 10 10 10z M12 6v6l4 2",
        "mail": "M4 4h16c1.1 0 2 .9 2 2v12c0 1.1-.9 2-2 2H4c-1.1 0-2-.9-2-2V6c0-1.1.9-2 2-2z M22 6l-10 7L2 6",
        "log-out": "M9 21H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h4 M16 17l5-5-5-5 M21 12H9",
        "home": "M3 9l9-7 9 7v11a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z M9 22V12h6v10",
        "globe": "M12 22c5.523 0 10-4.477 10-10S17.523 2 12 2 2 6.477 2 12s4.477 10 10 10z M2 12h20 M12 2a15.3 15.3 0 0 1 4 10 15.3 15.3 0 0 1-4 10 15.3 15.3 0 0 1-4-10 15.3 15.3 0 0 1 4-10z",
        "file-text": "M15 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V7z M14 2v4a2 2 0 0 0 2 2h4 M10 9H8 M16 13H8 M16 17H8",
        "wand-sparkles": "M15 4V2 M15 16v-2 M8 9h2 M20 9h2 M17.8 11.8l1.4 1.4 M17.8 6.2l1.4-1.4 M11.8 6.2l-1.4-1.4 M6 22l8-8 M11 13l3 3 M12 3l1.5 4.5L18 9l-4.5 1.5L12 15l-1.5-4.5L6 9l4.5-1.5L12 3z",
        "venetian-mask": "M20 12c0-4.4-3.6-8-8-8s-8 3.6-8 8c0 3 2 5.5 4.5 6.5L8 22h8l-1.5-3.5C18 17.5 20 15 20 12z M12 4c2.2 0 4 1.8 4 4s-1.8 4-4 4-4-1.8-4-4 1.8-4 4-4z",
        "pencil": "M17 3a2.85 2.83 0 1 1 4 4L7.5 20.5 2 22l1.5-5.5Z",
        "pencil-line": "M17 3a2.85 2.83 0 1 1 4 4L7.5 20.5 2 22l1.5-5.5Z M11 5l4 4",
        "flip-horizontal-2": "M8 3H5a2 2 0 0 0-2 2v3 M21 8V5a2 2 0 0 0-2-2h-3 M3 16v3a2 2 0 0 0 2 2h3 M16 21h3a2 2 0 0 0 2-2v-3 M4 7l4-4 4 4 M16 17l4 4 4-4",
        "power": "M18.36 6.64a9 9 0 1 1-12.73 0 M12 2v10",
        "volume-2": "M11 5L6 9H2v6h4l5 4V5z M19.07 4.93a10 10 0 0 1 0 14.14 M15.54 8.46a5 5 0 0 1 0 7.07",
        "disc": "M12 22c5.523 0 10-4.477 10-10S17.523 2 12 2 2 6.477 2 12s4.477 10 10 10z M12 10a2 2 0 1 0 0 4 2 2 0 0 0 0-4z",
        "scan-line": "M3 7V5a2 2 0 0 1 2-2h2 M17 3h2a2 2 0 0 1 2 2v2 M21 17v2a2 2 0 0 1-2 2h-2 M7 21H5a2 2 0 0 1-2-2v-2 M7 12h10",
        "square-stack": "M4 16l-4-4 4-4 M20 16l4-4-4-4 M14 8l-4 4 4 4 M8 2l4 4-4 4",
        "blend-mode": "M2 12s3-7 10-7 10 7 10 7-3 7-10 7-10-7-10-7z",
        "panel-top": "M2 3h20v9H2z M12 12v9 M2 12h20",
        "git-compare": "M12 3v18 M8 8l-4 4 4 4 M16 8l4 4-4 4",
        "equal": "M5 9h14 M5 15h14",
        "shield": "M12 22s8-4 8-10V5l-8-3-8 3v7c0 6 8 10 8 10z",
        "shield-check": "M12 22s8-4 8-10V5l-8-3-8 3v7c0 6 8 10 8 10z M9 12l2 2 4-4",
        "shield-alert": "M12 22s8-4 8-10V5l-8-3-8 3v7c0 6 8 10 8 10z M12 8v4 M12 16h.01",
        "key": "M21 2l-2 2m-7.61 7.61a5.5 5.5 0 1 1-7.778 7.778 5.5 5.5 0 0 1 7.777-7.777zm0 0L15.5 7.5m0 0l3 3L22 7l-3-3m-3.5 3l-2-2",
        "wallet": "M21 12V7H5a2 2 0 0 1 0-4h14v4 M3 5v14a2 2 0 0 0 2 2h16v-5 M18 12a2 2 0 0 0 0 4h4v-4Z",
        "coins": "M8 8a4 4 0 1 0 0-4 4 4 0 0 0 0 4z M6 8v8a4 4 0 1 0 8 0V8 M14 6a4 4 0 1 0 0 4 M18 10a4 4 0 1 0 0-8 M14 10v8a4 4 0 1 0 8 0v-8",
        "arrow-right": "M5 12h14 M12 5l7 7-7 7",
        "arrow-up-right": "M7 17L17 7 M7 7h10v10",
        "maximize-2": "M15 3h6v6 M9 21H3v-6 M21 3l-7 7 M3 21l7-7",
        "minimize-2": "M4 14h6v6 M20 10h-6V4 M14 10l7-7 M3 21l7-7",
        "badge-check": "M3.85 8.62a4 4 0 0 1 4.78-4.77 4 4 0 0 1 6.74 0 4 4 0 0 1 4.78 4.78 4 4 0 0 1 0 6.74 4 4 0 0 1-4.77 4.78 4 4 0 0 1-6.75 0 4 4 0 0 1-4.78-4.77 4 4 0 0 1 0-6.76z M9 12l2 2 4-4",
        "timer": "M10 2h4 M12 22a8 8 0 1 0 0-16 8 8 0 0 0 0 16z M12 6v6l4 2",
        "film": "M3 5a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z M7 3v18 M17 3v18 M3 8h4 M3 16h4 M17 8h4 M17 16h4 M3 12h18",
        "save": "M19 21H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h11l5 5v11a2 2 0 0 1-2 2z M17 21v-8H7v8 M7 3v5h8",
        "log-in": "M15 3h4a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2h-4 M10 17l5-5-5-5 M15 12H3",
        "user-plus": "M16 21v-2a4 4 0 0 0-4-4H6a4 4 0 0 0-4 4v2 M9 11a4 4 0 1 0 0-8 4 4 0 0 0 0 8z M19 8v6 M22 11h-6",
        "camera-off": "M2 2l20 20 M9.88 9.88a3 3 0 1 0 4.24 4.24 M10.73 5.08A10.43 10.43 0 0 1 12 5c7 0 10 7 10 7a13.16 13.16 0 0 1-1.67 2.68 M6.61 6.61A13.526 13.526 0 0 0 2 12s3 7 10 7a9.74 9.74 0 0 0 5.39-1.61 M9.9 4.2A9.5 9.5 0 0 1 12 4c7 0 10 7 10 7a13.16 13.16 0 0 1-1.67 2.68",
        "image-off": "M3 5a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z M2 2l20 20 M9 9a2 2 0 1 0 0-4 2 2 0 0 0 0 4z",
        "infinity": "M12 12c-2-2.67-4-4-6-4a4 4 0 1 0 0 8c2 0 4-1.33 6-4zm0 0c2 2.67 4 4 6 4a4 4 0 0 0 0-8c-2 0-4 1.33-6 4z",
        "bot": "M12 8V4H8 M12 4h4 M5 8a2 2 0 0 1 2-2h10a2 2 0 0 1 2 2v10a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2z M9 11h.01 M15 11h.01 M9 15h6",
        "palette": "M12 22a10 10 0 1 1 0-20 10 10 0 0 1 0 20z M8.5 10.5h.01 M12 7.5h.01 M15.5 10.5h.01 M7 15a5 5 0 0 0 10 0",
        "sliders": "M4 21v-7 M4 10V3 M12 21v-9 M12 8V3 M20 21v-5 M20 12V3 M1 14h6 M9 8h6 M17 16h6",
        "circle-alert": "M12 22c5.523 0 10-4.477 10-10S17.523 2 12 2 2 6.477 2 12s4.477 10 10 10z M12 8v4 M12 16h.01",
        "loader": "M21 12a9 9 0 1 1-6.219-8.56",
        "tv": "M3 6a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2v12a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z M8 2l4 4 4-4",
        "music": "M9 18V5l12-2v13 M9 18a3 3 0 1 1-6 0 3 3 0 0 1 6 0z M21 16a3 3 0 1 1-6 0 3 3 0 0 1 6 0z"
    })

    function pathFor(iconName, pathTable) {
        // QML may evaluate bindings before the JS table is available.
        if (!pathTable)
            return ""
        // Bracket lookup alone also finds Object.prototype members (for
        // example __proto__ and constructor). Only own string values are SVG.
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
            ? pathFor(root.name || "circle", root.paths)
            : ""

    Shape {
        anchors.fill: parent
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