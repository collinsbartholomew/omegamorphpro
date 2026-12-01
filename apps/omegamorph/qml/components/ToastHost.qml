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
    readonly property int edgeOffset: parent && parent.width < Metrics.mobileBreakpoint ? Metrics.spacingLg : Metrics.spacingXl
    readonly property real availableHeight: Math.max(0, (parent ? parent.height : Metrics.windowHeight) - edgeOffset * 2)

    signal dismissed(int toastId)
    signal actionInvoked(int toastId, string actionText)

    anchors.right: parent.right
    anchors.bottom: parent.bottom
    anchors.rightMargin: edgeOffset
    anchors.bottomMargin: edgeOffset
    width: Math.min(356, Math.max(0, (parent ? parent.width : 356) - edgeOffset * 2))
    height: Math.min(Math.max(0, stack.contentHeight), availableHeight)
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
        height: parent.height
        spacing: 14
        interactive: contentHeight > height
        boundsBehavior: Flickable.StopAtBounds
        activeFocusOnTab: interactive
        model: toastModel
        onCountChanged: Qt.callLater(function() {
            if (count > 0)
                positionViewAtEnd()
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
            color: Colors.background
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
                onEntered: card.model.hovered = true
                onExited: card.model.hovered = false
            }

            RowLayout {
                id: toastRow

                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.margins: Metrics.spacingLg
                spacing: 6

                Item {
                    Layout.preferredWidth: 16
                    Layout.preferredHeight: 16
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
                        size: 16
                        strokeWidth: 2
                        color: card.severityColor
                        trackColor: Colors.border
                        Accessible.ignored: true
                    }
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    Layout.alignment: Qt.AlignVCenter
                    spacing: 2

                    Text {
                        Layout.fillWidth: true
                        text: card.model.message
                        color: Colors.foreground
                        font.family: Theme.fontBody.family
                        font.pixelSize: 13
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
                        font.pixelSize: 13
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
                    onActiveFocusChanged: card.model.focused = activeFocus

                    background: Rectangle {
                        color: closeToast.down || closeToast.hovered ? Colors.secondary : Colors.background
                        border.color: closeToast.activeFocus ? Colors.foreground : Colors.border
                        border.width: closeToast.activeFocus ? Metrics.focusRingWidth : Metrics.borderWidth
                        radius: Metrics.radiusFull
                    }

                    contentItem: Item {
                        implicitWidth: 16
                        implicitHeight: 16
                        Accessible.ignored: true

                        Rectangle {
                            anchors.centerIn: parent
                            width: 16
                            height: 2
                            radius: Metrics.radiusXs
                            rotation: 45
                            color: Colors.foreground
                        }

                        Rectangle {
                            anchors.centerIn: parent
                            width: 16
                            height: 2
                            radius: Metrics.radiusXs
                            rotation: -45
                            color: Colors.foreground
                        }
                    }

                    onClicked: root.removeById(card.model.toastId)
                }
            }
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
        return type === "loading" ? 0 : Math.max(0, defaultDuration)
    }

    function show(message, type, detail, actionText, callback, requestedDuration) {
        var text = String(message || "")
        var description = String(detail || "")
        var kind = normalizedType(type)
        var action = String(actionText || "")
        if (text.length === 0 && description.length === 0)
            return -1
        var total = lifetime(kind, requestedDuration)
        for (let index = 0; index < toastModel.count; ++index) {
            const existing = toastModel.get(index)
            if (existing.message === text && existing.type === kind) {
                const existingId = existing.toastId
                if (typeof callback === "function")
                    callbacks[existingId] = callback
                toastModel.set(index, {
                    "detail": description,
                    "actionText": action,
                    "remaining": total,
                    "total": total,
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
        while (toastModel.count > Math.max(1, maxToasts))
            removeByIndex(0)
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
