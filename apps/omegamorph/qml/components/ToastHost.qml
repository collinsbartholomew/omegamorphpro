pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Item {
    id: root

    property int maxToasts: 3
    property int defaultDuration: 4000
    property int sequence: 0
    property var callbacks: ({})
    readonly property int count: toastModel.count
    readonly property bool compact: parent ? parent.width < Metrics.mobileBreakpoint : false
    readonly property int edgeOffset: parent && parent.width < Metrics.mobileBreakpoint ? Metrics.spacingLg : Metrics.spacingXl
    readonly property int dismissAllHeight: dismissAll.visible ? dismissAll.height + Metrics.spacingMd : Metrics.spacingNone
    readonly property real availableHeight: Math.max(0, (parent ? parent.height : Metrics.windowHeight) - edgeOffset * 2)

    signal dismissed(int toastId)
    signal actionInvoked(int toastId, string actionText)

    anchors.right: parent.right
    anchors.bottom: parent.bottom
    anchors.rightMargin: edgeOffset
    anchors.bottomMargin: edgeOffset
    width: Math.min(Metrics.toastWidth, Math.max(0, (parent ? parent.width : Metrics.toastWidth) - edgeOffset * 2))
    height: Math.min(Math.max(0, stack.contentHeight + dismissAllHeight), availableHeight)
    clip: true
    z: Theme.zToast

    Accessible.role: Accessible.Notification
    Accessible.name: qsTr("Notifications")
    Accessible.focusable: false

    ListModel {
        id: toastModel
    }

    ListView {
        id: stack

        anchors.bottom: parent.bottom
        width: parent.width
        height: Math.max(0, parent.height - root.dismissAllHeight)
        spacing: Metrics.spacingMd
        interactive: contentHeight > height
        boundsBehavior: Flickable.StopAtBounds
        activeFocusOnTab: interactive
        model: toastModel
        onCountChanged: Qt.callLater(function() {
            if (root.count > 0)
                stack.positionViewAtEnd()
        })

        Accessible.role: Accessible.List
        Accessible.name: root.Accessible.name
        Accessible.focusable: activeFocusOnTab

        Keys.onUpPressed: function(event) {
            contentY = Math.max(0, contentY - Metrics.minimumTouchTarget)
            event.accepted = interactive
        }
        Keys.onDownPressed: function(event) {
            contentY = Math.max(0, Math.min(contentHeight - height, contentY + Metrics.minimumTouchTarget))
            event.accepted = interactive
        }
        Keys.onPressed: function(event) {
            switch (event.key) {
            case Qt.Key_Home:
                contentY = 0
                event.accepted = interactive
                break
            case Qt.Key_End:
                contentY = Math.max(0, contentHeight - height)
                event.accepted = interactive
                break
            default:
                event.accepted = false
                break
            }
        }

        delegate: Rectangle {
            id: card

            required property var model
            readonly property color severityColor: model.type === "error" ? Colors.error : model.type === "warning" ? Colors.warning : model.type === "success" ? Colors.success : model.type === "info" ? Colors.info : Colors.foreground

            width: stack.width
            implicitHeight: toastRow.implicitHeight + Metrics.spacing2xl
            height: implicitHeight
            color: Colors.card
            border.color: activeFocus ? Colors.focusRingStrong : Colors.border
            border.width: activeFocus ? Metrics.focusRingWidth : Metrics.borderWidth
            radius: Metrics.radiusMd
            activeFocusOnTab: true
            Accessible.role: model.type === "error" ? Accessible.AlertMessage : Accessible.StatusBar
            Accessible.name: model.detail.length > 0 ? model.message + ". " + model.detail : model.message
            Accessible.focusable: true
            Keys.onEscapePressed: function(event) {
                event.accepted = true
                root.removeById(model.toastId)
            }

            onActiveFocusChanged: model.focused = activeFocus

            MouseArea {
                anchors.fill: parent
                acceptedButtons: Qt.NoButton
                hoverEnabled: true
                Accessible.ignored: true
                onEntered: card.model.hovered = true
                    onExited: card.model.hovered = false
                }

            RowLayout {
                id: toastRow

                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.margins: Metrics.spacingLg
                spacing: Metrics.spacingSm

                Item {
                    Layout.preferredWidth: Metrics.iconSm
                    Layout.preferredHeight: Metrics.iconSm
                    Layout.alignment: Qt.AlignTop
                    Accessible.ignored: true

                    Text {
                        anchors.centerIn: parent
                        visible: card.model.type !== "loading"
                        text: card.model.type === "success" ? "✓" : card.model.type === "error" ? "×" : card.model.type === "warning" ? "!" : "i"
                        color: card.severityColor
                        font: Theme.fontStrong
                    }

                    BusyIndicator {
                        anchors.centerIn: parent
                        visible: card.model.type === "loading"
                        size: Metrics.iconSm
                        strokeWidth: Metrics.iconStrokeStrong
                        color: card.severityColor
                        trackColor: Colors.border
                        Accessible.ignored: true
                    }
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.alignment: Qt.AlignVCenter
                    spacing: Metrics.spacing2xs

                    Text {
                        Layout.fillWidth: true
                        text: card.model.message
                        color: Colors.foreground
                        font.family: Theme.fontBody.family
                        font.pixelSize: Theme.fontSizeMono
                        font.weight: Theme.fontWeightMedium
                        lineHeight: 1.5
                        wrapMode: Text.Wrap
                        textFormat: Text.PlainText
                        Accessible.ignored: true
                    }

                    Text {
                        Layout.fillWidth: true
                        visible: card.model.detail.length > 0
                        text: card.model.detail
                        color: Colors.mutedForeground
                        font.family: Theme.fontBody.family
                        font.pixelSize: Theme.fontSizeMono
                        font.weight: Theme.fontWeightRegular
                        lineHeight: 1.4
                        wrapMode: Text.Wrap
                        textFormat: Text.PlainText
                        Accessible.ignored: true
                    }
                }

                Button {
                    id: toastAction

                    visible: card.model.actionText.length > 0
                    Layout.alignment: Qt.AlignVCenter
                    Layout.minimumHeight: Metrics.minimumTouchTarget
                    implicitWidth: Math.min(144, Math.max(Metrics.minimumTouchTarget, actionLabel.implicitWidth + Metrics.spacingLg))
                    implicitHeight: Metrics.minimumTouchTarget
                    padding: 0
                    focusPolicy: Qt.StrongFocus
                    Accessible.role: Accessible.Button
                    Accessible.name: card.model.actionText
                    Keys.onReturnPressed: function(event) {
                        if (!event.isAutoRepeat && toastAction.enabled)
                            toastAction.clicked();
                        event.accepted = toastAction.enabled;
                    }
                    Keys.onEnterPressed: function(event) {
                        if (!event.isAutoRepeat && toastAction.enabled)
                            toastAction.clicked();
                        event.accepted = toastAction.enabled;
                    }
                    onActiveFocusChanged: card.model.focused = activeFocus

                    background: Rectangle {
                        color: toastAction.down || toastAction.hovered ? Colors.primaryHover : Colors.primary
                        border.color: toastAction.activeFocus ? Colors.accent : Colors.primary
                        border.width: toastAction.activeFocus ? Metrics.focusRingWidth : Metrics.borderWidth
                        radius: Metrics.radiusSm
                    }

                    contentItem: Text {
                        id: actionLabel

                        text: card.model.actionText
                        color: Colors.textOnPrimary
                        font: Theme.fontLabel
                        horizontalAlignment: Text.AlignHCenter
                        verticalAlignment: Text.AlignVCenter
                        elide: Text.ElideRight
                        Accessible.ignored: true
                    }

                    onClicked: root.invokeAction(card.model.toastId)
                }

                Button {
                    id: closeToast

                    visible: card.model.type !== "loading"
                    Layout.alignment: Qt.AlignTop
                    Layout.preferredWidth: Metrics.minimumTouchTarget
                    Layout.preferredHeight: Metrics.minimumTouchTarget
                    padding: 0
                    focusPolicy: Qt.StrongFocus
                    Accessible.role: Accessible.Button
                    Accessible.name: qsTr("Close notification")
                    Keys.onReturnPressed: function(event) {
                        if (!event.isAutoRepeat && closeToast.enabled)
                            closeToast.clicked();
                        event.accepted = closeToast.enabled;
                    }
                    Keys.onEnterPressed: function(event) {
                        if (!event.isAutoRepeat && closeToast.enabled)
                            closeToast.clicked();
                        event.accepted = closeToast.enabled;
                    }
                    onActiveFocusChanged: card.model.focused = activeFocus

                    background: Rectangle {
                        color: closeToast.down || closeToast.hovered ? Colors.secondary : Colors.background
                        border.color: closeToast.activeFocus ? Colors.foreground : Colors.border
                        border.width: closeToast.activeFocus ? Metrics.focusRingWidth : Metrics.borderWidth
                        radius: Metrics.radiusFull
                    }

                    contentItem: Item {
                        implicitWidth: Metrics.iconSm
                        implicitHeight: Metrics.iconSm
                        Accessible.ignored: true

                        Rectangle {
                            anchors.centerIn: parent
                            width: Metrics.iconSm
                            height: Metrics.borderWidthStrong
                            radius: Metrics.radiusXs
                            rotation: 45
                            color: Colors.foreground
                        }

                        Rectangle {
                            anchors.centerIn: parent
                            width: Metrics.iconSm
                            height: Metrics.borderWidthStrong
                            radius: Metrics.radiusXs
                            rotation: -45
                            color: Colors.foreground
                        }
                    }

                    onClicked: root.removeById(card.model.toastId)
                }
            }

            Item {
                id: countdown

                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                anchors.leftMargin: Metrics.spacingSm
                anchors.rightMargin: Metrics.spacingSm
                height: Metrics.borderWidth
                visible: card.model.total > 0
                Accessible.ignored: true

                Rectangle {
                    anchors.fill: parent
                    radius: Metrics.radiusXs
                    color: Colors.border
                    Accessible.ignored: true
                }

                Rectangle {
                    anchors.left: parent.left
                    anchors.top: parent.top
                    anchors.bottom: parent.bottom
                    width: countdown.width * Math.max(0, Math.min(1, card.model.remaining / Math.max(1, card.model.total)))
                    radius: Metrics.radiusXs
                    color: card.severityColor
                    opacity: Theme.inactiveOpacity
                    Accessible.ignored: true
                }
            }
        }
    }

    Rectangle {
        id: dismissAll

        anchors.top: parent.top
        anchors.right: parent.right
        visible: toastModel.count > 1
        implicitWidth: Math.min(root.width, Math.max(root.compact ? Metrics.minimumTouchTarget : Metrics.chipHeight,
                dismissAllLabel.implicitWidth + Metrics.spacingLg))
        implicitHeight: root.compact ? Metrics.minimumTouchTarget : Metrics.chipHeight
        width: implicitWidth
        height: implicitHeight
        radius: Metrics.radiusSm
        color: dismissAllHover.containsMouse || dismissAll.activeFocus ? Colors.secondary : Colors.card
        border.color: dismissAll.activeFocus ? Colors.foreground : Colors.border
        border.width: dismissAll.activeFocus ? Metrics.focusRingWidth : Metrics.borderWidth
        activeFocusOnTab: visible
        focusPolicy: Qt.StrongFocus
        Accessible.role: Accessible.Button
        Accessible.name: qsTr("Dismiss all notifications")
        Keys.onReturnPressed: root.dismiss()
        Keys.onSpacePressed: root.dismiss()

        Text {
            id: dismissAllLabel

            anchors.centerIn: parent
            text: qsTr("Dismiss all")
            color: Colors.textSecondary
            font: Theme.fontSmall
            Accessible.ignored: true
        }

        MouseArea {
            id: dismissAllHover

            anchors.fill: parent
            hoverEnabled: true
            Accessible.ignored: true
            onClicked: root.dismiss()
        }
    }

    Rectangle {
        anchors.fill: parent
        radius: Metrics.radiusMd
        color: Colors.transparent
        border.width: stack.activeFocus ? Metrics.focusRingWidth : 0
        border.color: Colors.focusRingStrong
        Accessible.ignored: true
    }

    function normalizedType(value) {
        var type = String(value || "info").toLowerCase()
        return type === "success" || type === "warning" || type === "error" || type === "loading" || type === "default" ? type : "info"
    }

    function lifetime(type, requestedDuration) {
        if (requestedDuration !== undefined && requestedDuration !== null)
            return Math.max(0, Number(requestedDuration) || 0)
        if (type === "loading" || type === "error")
            return 0
        return Math.max(0, defaultDuration)
    }

    function isSticky(type, actionText, requestedDuration) {
        if (requestedDuration !== undefined && requestedDuration !== null)
            return false
        return type === "error" || type === "loading" || String(actionText || "").length > 0
    }

    function show(message, type, detail, actionText, callback, requestedDuration) {
        var text = String(message || "")
        var description = String(detail || "")
        var kind = normalizedType(type)
        var action = String(actionText || "")
        if (text.length === 0 && description.length === 0)
            return -1
        var total = lifetime(kind, requestedDuration)
        if (isSticky(kind, action, requestedDuration))
            total = 0
        for (let index = 0; index < toastModel.count; ++index) {
            const existing = toastModel.get(index)
            if (existing.message === text && existing.type === kind) {
                const existingId = existing.toastId
                const mergedAction = action.length > 0 ? action : existing.actionText
                const mergedTotal = isSticky(kind, mergedAction, requestedDuration) ? 0 : lifetime(kind, requestedDuration)
                if (typeof callback === "function")
                    callbacks[existingId] = callback
                toastModel.set(index, {
                    "detail": description,
                    "actionText": mergedAction,
                    "remaining": mergedTotal,
                    "total": mergedTotal,
                    "hovered": existing.hovered,
                    "focused": existing.focused
                })
                if (index !== toastModel.count - 1)
                    toastModel.move(index, toastModel.count - 1, 1)
                return existingId
            }
        }
        var id = ++sequence
        if (typeof callback === "function")
            callbacks[id] = callback
        toastModel.append({
            "toastId": id,
            "message": text,
            "type": kind,
            "detail": description,
            "actionText": action,
            "remaining": total,
            "total": total,
            "hovered": false,
            "focused": false
        })
        trim()
        return id
    }

    function trim() {
        while (toastModel.count > Math.max(1, maxToasts)) {
            let drop = -1
            for (let index = 0; index < toastModel.count; ++index) {
                if (toastModel.get(index).total > 0) {
                    drop = index
                    break
                }
            }
            if (drop < 0) {
                for (let index = 0; index < toastModel.count; ++index) {
                    if (toastModel.get(index).type === "info") {
                        drop = index
                        break
                    }
                }
                if (drop < 0)
                    drop = 0
            }
            removeByIndex(drop)
        }
    }

    function removeByIndex(index) {
        if (index < 0 || index >= toastModel.count)
            return
        var id = toastModel.get(index).toastId
        delete callbacks[id]
        toastModel.remove(index)
        dismissed(id)
    }

    function removeById(id) {
        for (let index = 0; index < toastModel.count; ++index) {
            if (toastModel.get(index).toastId === id) {
                removeByIndex(index)
                return
            }
        }
        delete callbacks[id]
    }

    function dismissToast(id) {
        removeById(id)
    }

    function dismiss() {
        for (let index = toastModel.count - 1; index >= 0; --index)
            removeByIndex(index)
        callbacks = {}
    }

    function clear() {
        dismiss()
    }

    function invokeAction(id) {
        for (let index = 0; index < toastModel.count; ++index) {
            const item = toastModel.get(index)
            if (item.toastId === id) {
                const callback = callbacks[id]
                const label = item.actionText
                delete callbacks[id]
                actionInvoked(id, label)
                if (typeof callback === "function")
                    callback()
                removeById(id)
                return
            }
        }
    }

    Timer {
        interval: 250
        repeat: true
        running: toastModel.count > 0
        onTriggered: {
            for (let index = toastModel.count - 1; index >= 0; --index) {
                const item = toastModel.get(index)
                if (item.total <= 0 || item.hovered || item.focused || stack.activeFocus)
                    continue
                const remaining = item.remaining - interval
                if (remaining <= 0)
                    root.removeByIndex(index)
                else
                    toastModel.setProperty(index, "remaining", remaining)
            }
        }
    }
}
