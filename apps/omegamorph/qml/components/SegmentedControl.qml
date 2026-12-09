pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick

Item {
    id: root

    property var model: []
    property var currentValue: ""
    property bool equalWidths: false
    property string variant: "toggle"
    property string accessibleName: ""
    readonly property int count: model && model.length !== undefined ? model.length : 0
    readonly property bool mirrored: Application.layoutDirection === Qt.RightToLeft
    readonly property color transparentColor: Colors.transparent
    readonly property color brandColor: Colors.accent
    readonly property real trackHeight: variant === "underline" ? Metrics.minimumTouchTarget
            : Platform.mobile ? segmentHeight + 2 * trackPadding
            : variant === "toggle" ? Metrics.controlHeightSm : Metrics.inputHeightCompact
    readonly property real trackPadding: variant === "default" ? Metrics.spacingXs - Metrics.borderWidth
            : variant === "toggle" ? Metrics.radiusXs : 0
    readonly property real segmentHeight: variant === "underline" ? Metrics.minimumTouchTarget
            : Platform.mobile ? Metrics.minimumTouchTarget
            : variant === "toggle" ? Metrics.chipHeight
            : variant === "pills" ? Metrics.controlHeightSm
            : Metrics.chipHeight + Metrics.borderWidth
    readonly property real segmentSpacing: variant === "pills" ? Metrics.spacingXs : 0
    readonly property real segmentHorizontalPadding: variant === "pills" ? Metrics.spacingMd
            : variant === "underline" ? (width >= Metrics.mobileBreakpoint ? Metrics.spacingXl : Metrics.spacingLg)
            : Metrics.spacingSm

    signal activated(var value)

    implicitWidth: preferredWidth()
    implicitHeight: Math.max(Metrics.minimumTouchTarget, trackHeight)
    width: implicitWidth
    height: implicitHeight
    activeFocusOnTab: enabled && count > 0
    focusPolicy: root.activeFocusOnTab ? Qt.StrongFocus : Qt.NoFocus
    opacity: enabled ? 1 : Theme.disabledOpacity
    LayoutMirroring.enabled: mirrored
    LayoutMirroring.childrenInherit: true

    Accessible.role: Accessible.PageTabList
    Accessible.focusable: activeFocusOnTab
    Accessible.name: root.accessibleName
    Accessible.description: qsTr("Use the left and right arrow keys to change selection.")
    Accessible.onPressAction: root.activateCurrent()

    function itemAt(index) {
        return index >= 0 && index < count ? model[index] : undefined
    }

    function valueAt(index) {
        var item = itemAt(index)
        if (item === undefined || item === null)
            return ""
        if (typeof item === "object")
            return item.value !== undefined ? item.value : item.label !== undefined ? item.label : ""
        return item
    }

    function labelAt(index) {
        var item = itemAt(index)
        if (item === undefined || item === null)
            return ""
        if (typeof item === "object" && item.label !== undefined)
            return String(item.label)
        return String(valueAt(index))
    }

    function itemEnabled(index) {
        var item = itemAt(index)
        return root.enabled && !(item !== null && typeof item === "object"
                && (item.enabled === false || item.disabled === true))
    }

    function currentIndex() {
        for (let i = 0; i < count; ++i) {
            if (valueAt(i) === currentValue)
                return i
        }
        return -1
    }

    function activateIndex(index) {
        if (index < 0 || index >= count || !itemEnabled(index))
            return false
        root.activated(valueAt(index))
        return true
    }

    function activateCurrent() {
        var index = currentIndex()
        if (index >= 0)
            return activateIndex(index)
        for (let i = 0; i < count; ++i) {
            if (activateIndex(i))
                return true
        }
        return false
    }

    function move(step) {
        if (count === 0 || !root.enabled)
            return false
        var index = currentIndex()
        if (index < 0)
            index = step > 0 ? -1 : 0
        for (let i = 0; i < count; ++i) {
            index = (index + step + count) % count
            if (activateIndex(index))
                return true
        }
        return false
    }

    function activateEdge(last) {
        for (let i = 0; i < count; ++i) {
            const index = last ? count - 1 - i : i
            if (activateIndex(index))
                return true
        }
        return false
    }

    function preferredWidth() {
        var result = 2 * trackPadding + Math.max(0, repeater.count - 1) * segmentSpacing
        for (let i = 0; i < repeater.count; ++i) {
            const segment = repeater.itemAt(i)
            result += segment ? segment.implicitWidth : Metrics.minimumTouchTarget
        }
        return result
    }

    Keys.onLeftPressed: function(event) {
        event.accepted = root.move(root.mirrored ? 1 : -1)
    }
    Keys.onRightPressed: function(event) {
        event.accepted = root.move(root.mirrored ? -1 : 1)
    }
    Keys.onPressed: function(event) {
        switch (event.key) {
        case Qt.Key_Home:
            event.accepted = root.activateEdge(false)
            break
        case Qt.Key_End:
            event.accepted = root.activateEdge(true)
            break
        default:
            event.accepted = false
            break
        }
    }
    Keys.onSpacePressed: function(event) {
        event.accepted = root.activateCurrent()
    }
    Keys.onReturnPressed: function(event) {
        event.accepted = root.activateCurrent()
    }
    Keys.onEnterPressed: function(event) {
        event.accepted = root.activateCurrent()
    }

    Rectangle {
        id: track

        objectName: "track"
        anchors.centerIn: parent
        width: root.width
        height: root.trackHeight
        color: root.variant === "default" ? Colors.mutedSurface
                : root.variant === "toggle" ? Colors.card : root.transparentColor
        radius: root.variant === "default" ? Metrics.radiusBase
                : root.variant === "toggle" || root.variant === "pills" ? Metrics.radiusFull : Metrics.radiusNone
    }

    Row {
        id: row

        anchors.fill: track
        anchors.margins: root.trackPadding
        spacing: root.segmentSpacing
        layoutDirection: root.mirrored ? Qt.RightToLeft : Qt.LeftToRight

        Repeater {
            id: repeater

            model: root.model
            delegate: Item {
                id: segment

                required property var modelData
                required property int index
                readonly property bool selected: root.currentValue === root.valueAt(index)
                readonly property bool enabledItem: root.itemEnabled(index)
                readonly property real naturalWidth: root.variant === "toggle" ? Metrics.spacing5xl
                        : Math.max(Metrics.minimumTouchTarget, label.implicitWidth + 2 * root.segmentHorizontalPadding)

                implicitWidth: naturalWidth
                implicitHeight: row.height
                width: root.equalWidths ? Math.max(0, (row.width - Math.max(0, root.count - 1)
                        * root.segmentSpacing) / Math.max(1, root.count)) : naturalWidth
                height: row.height
                opacity: enabledItem ? 1 : Theme.disabledOpacity

                Accessible.role: Accessible.PageTab
                Accessible.name: root.labelAt(index)
                Accessible.description: qsTr("%1 of %2").arg(index + 1).arg(root.count)
                Accessible.selectable: segment.enabledItem
                Accessible.selected: segment.selected
                Accessible.focusable: false
                Accessible.onPressAction: root.activateIndex(segment.index)

                Rectangle {
                    id: segmentSurface

                    anchors.centerIn: parent
                    width: parent.width
                    height: root.segmentHeight
                    color: !segment.selected ? (segMa.containsMouse && segment.enabledItem ? Colors.hoverOverlay : root.transparentColor)
                            : root.variant === "toggle" ? Colors.primary
                            : root.variant === "pills" ? Colors.background
                            : root.variant === "default" ? Colors.selectedOverlay
                            : root.transparentColor
                    border.width: segment.selected && (root.variant === "default" || root.variant === "pills") ? Metrics.borderWidth : 0
                    border.color: root.variant === "default" ? Colors.inputBorder : Colors.border
                    radius: root.variant === "default" ? Metrics.radiusMd
                            : root.variant === "underline" ? Metrics.radiusNone : Metrics.radiusFull
                }

                Text {
                    id: label

                    anchors.centerIn: segmentSurface
                    width: Math.min(implicitWidth, Math.max(0, segmentSurface.width
                            - 2 * root.segmentHorizontalPadding))
                    text: root.labelAt(segment.index)
                    textFormat: Text.PlainText
                    color: segment.selected ? root.variant === "toggle" ? Colors.primaryForeground : Colors.foreground
                            : segMa.containsMouse && segment.enabledItem ? Colors.textSecondary
                            : Colors.mutedForeground
                    font.family: Theme.fontBody.family
                    font.pixelSize: Theme.fontBody.pixelSize
                    font.weight: root.variant === "default" ? Theme.fontWeightMedium : Theme.fontWeightRegular
                    horizontalAlignment: Text.AlignHCenter
                    elide: Text.ElideRight
                    Accessible.ignored: true
                }

                Rectangle {
                    anchors.left: segmentSurface.left
                    anchors.right: segmentSurface.right
                    anchors.bottom: segmentSurface.bottom
                    height: Metrics.dividerHeight
                    visible: root.variant === "underline" && segment.selected
                    color: root.brandColor
                }

                MouseArea {
                    id: segMa

                    anchors.centerIn: parent
                    width: parent.width
                    height: root.height
                    enabled: segment.enabledItem
                    hoverEnabled: true
                    cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                    preventStealing: true
                    Accessible.ignored: true
                    onPressed: root.forceActiveFocus(Qt.MouseFocusReason)
                    onClicked: root.activateIndex(segment.index)
                }
            }
        }
    }

    Rectangle {
        id: focusRing

        objectName: "focusRing"
        anchors.centerIn: track
        width: track.width + 2 * (Metrics.focusRingOffset + Metrics.focusRingWidth)
        height: track.height + 2 * (Metrics.focusRingOffset + Metrics.focusRingWidth)
        radius: track.radius > 0 ? track.radius + Metrics.focusRingOffset + Metrics.focusRingWidth : Metrics.radiusNone
        color: root.transparentColor
        border.width: root.activeFocus && root.enabled ? Metrics.focusRingWidth : 0
        border.color: Colors.focusRingStrong
    }
}
