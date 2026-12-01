import QtQuick
import QtQuick.Window
import LiveMorph

/**
 * Obsidian Hex tooltip: elevated surface, hairline border + crisp offset edge,
 * top placement is the caller's job (anchor above the control). Delay before
 * showing. Instant show/hide under the project-wide animation ban.
 * API: text, shown, showDelay, escapeClipping (default true), maxWidth.
 *
 * Clipped-parent handling: when any ancestor has clip:true (status pill,
 * list rows, toast cards, panels) the tooltip would be cut off, so while it
 * is displayed it re-parents itself to the window's root item, keeping its
 * scene position and clamped inside the window. The original parent and
 * anchor configuration are restored when it hides, so caller anchors keep
 * working unchanged.
 */
Rectangle {
    id: root
    property string text: ""
    property bool shown: false
    property real showDelay: 400
    property bool escapeClipping: true
    property real maxWidth: 300

    property bool _displayed: false

    // Saved anchor/parent state while escaped from a clipping ancestor.
    property Item _home: null
    property var _savedAnchors: null

    // Explicit geometry (never rely on the implicit fallback): callers anchor
    // the tooltip relative to their control; width/height track the content
    // size unless the caller overrides them.
    width: implicitWidth
    height: implicitHeight
    visible: opacity > 0
    z: Theme.zTooltip
    implicitWidth: Math.min(lbl.implicitWidth + 20, maxWidth)
    implicitHeight: lbl.implicitHeight + 12
    radius: Theme.radiusMd
    color: Colors.surfaceElevated
    border.color: Colors.surfaceBorder
    border.width: 1
    opacity: _displayed ? 1 : 0

    Accessible.role: Accessible.ToolTip
    Accessible.name: root.text
    Accessible.focusable: false

    // Crisp offset edge instead of a soft shadow (monochrome, no blur)
    Rectangle {
        anchors.fill: parent
        anchors.margins: -1
        radius: parent.radius + 1
        color: Colors.transparent
        border.width: 1
        border.color: Colors.border20
        z: Theme.zUnder
    }

    Text {
        id: lbl
        anchors.centerIn: parent
        width: Math.min(implicitWidth, root.maxWidth - 20)
        text: root.text
        color: Colors.textPrimary
        font.family: Theme.fontUi.family
        font.pixelSize: Theme.fontLabel.pixelSize
        font.weight: Font.Normal
        wrapMode: Text.WordWrap
        horizontalAlignment: Text.AlignHCenter
    }

    function _hasClippingAncestor() {
        var p = root.parent
        while (p) {
            if (p.clip === true)
                return true
            p = p.parent
        }
        return false
    }

    function _escape() {
        if (!escapeClipping || _home)
            return
        var win = root.Window.window
        var host = win ? win.contentItem : null
        if (!host || host === root.parent || !_hasClippingAncestor())
            return
        _home = root.parent
        // If the original parent dies while we are escaped (e.g. a list
        // delegate recycling), drop the saved state instead of re-parenting
        // back into a destroyed object.
        var homeRef = _home
        homeRef.destroyed.connect(function() {
            if (root._home === homeRef) {
                root._home = null
                root._savedAnchors = null
            }
        })
        _savedAnchors = {
            "left": anchors.left, "right": anchors.right,
            "top": anchors.top, "bottom": anchors.bottom,
            "horizontalCenter": anchors.horizontalCenter,
            "verticalCenter": anchors.verticalCenter,
            "fill": anchors.fill, "centerIn": anchors.centerIn,
            "baseline": anchors.baseline,
            "leftMargin": anchors.leftMargin, "rightMargin": anchors.rightMargin,
            "topMargin": anchors.topMargin, "bottomMargin": anchors.bottomMargin,
            "horizontalCenterOffset": anchors.horizontalCenterOffset,
            "verticalCenterOffset": anchors.verticalCenterOffset,
            "baselineOffset": anchors.baselineOffset
        }
        // Scene position (window contentItem coordinates) before re-parenting.
        var gp = root.mapToItem(null, 0, 0)
        anchors.left = undefined
        anchors.right = undefined
        anchors.top = undefined
        anchors.bottom = undefined
        anchors.horizontalCenter = undefined
        anchors.verticalCenter = undefined
        anchors.fill = undefined
        anchors.centerIn = undefined
        anchors.baseline = undefined
        root.parent = host
        root.x = gp.x
        root.y = gp.y
        // Keep the whole tooltip inside the window.
        root.x = Math.max(0, Math.min(root.x, Math.max(0, host.width - root.width)))
        root.y = Math.max(0, Math.min(root.y, Math.max(0, host.height - root.height)))
    }

    function _return() {
        if (!_home)
            return
        var home = _home
        var saved = _savedAnchors
        _home = null
        _savedAnchors = null
        if (!home)
            return
        root.parent = home
        if (saved) {
            anchors.left = saved.left
            anchors.right = saved.right
            anchors.top = saved.top
            anchors.bottom = saved.bottom
            anchors.horizontalCenter = saved.horizontalCenter
            anchors.verticalCenter = saved.verticalCenter
            anchors.fill = saved.fill
            anchors.centerIn = saved.centerIn
            anchors.baseline = saved.baseline
            anchors.leftMargin = saved.leftMargin
            anchors.rightMargin = saved.rightMargin
            anchors.topMargin = saved.topMargin
            anchors.bottomMargin = saved.bottomMargin
            anchors.horizontalCenterOffset = saved.horizontalCenterOffset
            anchors.verticalCenterOffset = saved.verticalCenterOffset
            anchors.baselineOffset = saved.baselineOffset
        }
    }

    on_DisplayedChanged: {
        if (_displayed)
            _escape()
        else
            _return()
    }

    onShownChanged: {
        if (shown) {
            // showDelay <= 0 means "show immediately" (no timer round-trip).
            if (showDelay <= 0)
                _displayed = true
            else
                delayTimer.restart()
        } else {
            delayTimer.stop()
            _displayed = false
        }
    }

    Timer {
        id: delayTimer
        interval: root.showDelay
        onTriggered: root._displayed = true
    }
}
