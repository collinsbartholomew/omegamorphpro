pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import OmegaMorph

Dialog {
    id: root

    property string dialogId: "preview-comparison"
    property var presetModel: Presets
    property string presetId: ""
    property url beforeSource: ""
    property url afterSource: ""
    property string beforeLabel: qsTr("STORED")
    property string afterLabel: qsTr("SELECTED")
    property string beforeText: ""
    property string afterText: ""
    property var preset: ({})
    property Item focusReturnItem: null
    property Item previousFocusItem: null

    readonly property bool hasImages: root.beforeSource.toString().length > 0 && root.afterSource.toString().length > 0
    readonly property bool hasText: root.beforeText.length > 0 || root.afterText.length > 0
    readonly property string presetName: root.preset !== null && root.preset !== undefined && root.preset.name !== undefined ? String(root.preset.name) : ""
    readonly property real dialogAvailableWidth: Overlay.overlay ? Overlay.overlay.width : (parent ? parent.width : Metrics.windowWidth)
    readonly property real dialogAvailableHeight: Overlay.overlay ? Overlay.overlay.height : (parent ? parent.height : Metrics.windowHeight)
    readonly property bool compact: root.dialogAvailableWidth < Metrics.breakpointSm
    readonly property real maximumDialogHeight: root.dialogAvailableHeight * 0.9
    readonly property real naturalHeight: flick.implicitHeight + root.topPadding + root.bottomPadding

    signal imageAccepted(url source)
    signal dismissed()

    function loadContext(data) {
        const context = data !== null && data !== undefined ? data : {}
        root.presetId = context.presetId !== undefined && context.presetId !== null ? String(context.presetId) : ""
        root.preset = root.presetId.length > 0 && root.presetModel !== null && root.presetModel !== undefined
                       ? root.presetModel.presetById(root.presetId) : ({})
        const storedImage = root.preset !== null && root.preset !== undefined
                ? String(root.preset.displayImage !== undefined && String(root.preset.displayImage).length > 0 ? root.preset.displayImage : (root.preset.imageUrl !== undefined ? root.preset.imageUrl : ""))
                : ""
        root.beforeSource = storedImage
        root.afterSource = context.afterImage !== undefined && context.afterImage !== null ? String(context.afterImage) : ""
        root.beforeText = root.preset !== null && root.preset !== undefined && root.preset.prompt !== undefined ? String(root.preset.prompt) : ""
        root.afterText = context.afterPrompt !== undefined && context.afterPrompt !== null ? String(context.afterPrompt) : ""
        root.beforeLabel = qsTr("STORED PRESET")
        root.afterLabel = root.afterSource.toString().length > 0 ? qsTr("SELECTED IMAGE") : qsTr("PREVIEW")
    }

    function acceptImage() {
        if (root.afterSource.toString().length === 0)
            return
        root.imageAccepted(root.afterSource)
        root.close()
    }

    function dismiss() {
        root.dismissed()
        root.close()
    }

    function scrollContent(flickable, key) {
        if (!flickable.activeFocusOnTab)
            return false
        const maximumY = Math.max(0, flickable.contentHeight - flickable.height)
        let nextY = flickable.contentY
        if (key === Qt.Key_Up)
            nextY -= 20
        else if (key === Qt.Key_Down)
            nextY += 20
        else if (key === Qt.Key_PageUp)
            nextY -= Math.max(20, flickable.height)
        else if (key === Qt.Key_PageDown)
            nextY += Math.max(20, flickable.height)
        else if (key === Qt.Key_Home)
            nextY = 0
        else if (key === Qt.Key_End)
            nextY = maximumY
        else
            return false
        flickable.contentY = Math.max(0, Math.min(maximumY, nextY))
        return true
    }

    function syncDialog() {
        if (App.activeDialog === root.dialogId) {
            root.loadContext(App.dialogData)
            if (!root.opened)
                root.open()
        } else if (root.opened) {
            root.close()
        }
    }

    modal: true
    focus: true
    closePolicy: Popup.CloseOnEscape
    anchors.centerIn: Overlay.overlay ? Overlay.overlay : parent
    width: Math.min(Metrics.dialogWidthLarge, Math.max(280, root.dialogAvailableWidth - Metrics.spacing2xl))
    height: Math.min(root.maximumDialogHeight, root.naturalHeight)
    padding: Metrics.spacingXl
    title: qsTr("COMPARE PREVIEW")
    standardButtons: Dialog.NoButton
    header: null

    Overlay.modal: Rectangle {
        color: Colors.scrimSoft
    }

    background: Rectangle {
        color: Colors.popover
        border.color: Colors.border
        border.width: Metrics.borderWidth
        radius: Metrics.radiusBase
        clip: true
    }

    onAboutToShow: {
        root.previousFocusItem = root.focusReturnItem
        if (!root.previousFocusItem && flick.Window.window)
            root.previousFocusItem = flick.Window.window.activeFocusItem
    }

    onOpened: Qt.callLater(function() {
        if (comparisonSlider.visible)
            comparisonSlider.forceActiveFocus()
        else
            closeButton.forceActiveFocus()
    })

    onClosed: {
        if (App.activeDialog === root.dialogId)
            App.closeDialog(root.dialogId)
        const item = root.focusReturnItem ? root.focusReturnItem : root.previousFocusItem
        root.previousFocusItem = null
        if (item) {
            Qt.callLater(function() {
                if (item && item.visible && item.enabled)
                    item.forceActiveFocus()
            })
        }
    }

    onRejected: root.dismiss()

    Component.onCompleted: root.syncDialog()

    Connections {
        target: App

        function onActiveDialogChanged() {
            root.syncDialog()
        }

        function onDialogDataChanged() {
            if (App.activeDialog === root.dialogId)
                root.loadContext(App.dialogData)
        }
    }

    Connections {
        target: root.presetModel

        function onPresetUpdated(id) {
            if (String(id) === root.presetId)
                root.preset = root.presetModel.presetById(root.presetId)
        }

        function onPresetRemoved(id) {
            if (String(id) === root.presetId && root.opened)
                root.close()
        }
    }

    contentItem: Flickable {
        id: flick

        Accessible.role: Accessible.Dialog
        Accessible.name: qsTr("COMPARE PREVIEW")
        Accessible.description: qsTr("COMPARE THE STORED PRESET WITH THE SELECTED IMAGE OR TEXT.")
        Accessible.focusable: true
        implicitHeight: Math.min(formColumn.implicitHeight, Math.max(1, root.maximumDialogHeight - root.topPadding - root.bottomPadding))
        contentWidth: width
        contentHeight: formColumn.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height
        ScrollBar.vertical: StyledScrollBar {
            accessibleName: qsTr("COMPARE PREVIEW VERTICAL SCROLL BAR")
        }

        ColumnLayout {
            id: formColumn

            width: flick.width
            spacing: Metrics.spacingLg

            RowLayout {
                Layout.fillWidth: true
                spacing: Metrics.spacingMd

                Text {
                    Layout.fillWidth: true
                    text: qsTr("COMPARE PREVIEW")
                    color: Colors.foreground
                    font: Theme.fontTitle
                    wrapMode: Text.WordWrap
                    Accessible.role: Accessible.Heading
                    Accessible.name: text
                    textFormat: Text.PlainText
                }

                IconButton {
                    id: closeButton

                    iconText: "×"
                    accessibleName: qsTr("CLOSE")
                    onClicked: root.dismiss()
                }
            }

            Text {
                Layout.fillWidth: true
                visible: root.presetName.length > 0
                text: root.presetName
                color: Colors.textCloud
                font: Theme.fontBody
                elide: Text.ElideRight
                textFormat: Text.PlainText
            }

            BeforeAfterSlider {
                id: comparisonSlider

                Layout.fillWidth: true
                visible: root.hasImages
                beforeSource: root.beforeSource
                afterSource: root.afterSource
                beforeLabel: root.beforeLabel
                afterLabel: root.afterLabel
                comparisonLabel: qsTr("COMPARE THE STORED PRESET IMAGE WITH THE SELECTED IMAGE")
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: Metrics.spacingLg
                visible: !root.hasImages && root.hasText

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: Metrics.spacingSm

                    Text {
                        text: root.beforeLabel
                        color: Colors.mutedForeground
                        font: Theme.fontLabel
                        textFormat: Text.PlainText
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        Layout.preferredHeight: Math.min(160, beforeTextLabel.implicitHeight + Metrics.spacingMd * 2)
                        radius: Metrics.radiusSm
                        color: Colors.card
                        border.width: beforeTextFlickable.activeFocus ? Metrics.focusRingWidth : Metrics.borderWidth
                        border.color: beforeTextFlickable.activeFocus ? Colors.foreground : Colors.border
                        clip: true

                        Flickable {
                            id: beforeTextFlickable

                            anchors.fill: parent
                            anchors.margins: Metrics.spacingMd
                            contentWidth: width
                            contentHeight: beforeTextLabel.implicitHeight
                            interactive: contentHeight > height
                            activeFocusOnTab: contentHeight > height
                            clip: true
                            Accessible.role: Accessible.Grouping
                            Accessible.name: root.beforeLabel
                            Accessible.description: qsTr("SCROLLABLE TEXT. USE THE ARROW KEYS, PAGE UP, PAGE DOWN, HOME, AND END TO READ IT.")
                            Accessible.focusable: activeFocusOnTab
                            Keys.onPressed: function(event) {
                                event.accepted = root.scrollContent(beforeTextFlickable, event.key)
                            }

                            Text {
                                id: beforeTextLabel

                                width: parent.width
                                text: root.beforeText.length > 0 ? root.beforeText : qsTr("NO STORED PROMPT")
                                color: Colors.foreground
                                font: Theme.fontBody
                                wrapMode: Text.Wrap
                                textFormat: Text.PlainText
                            }
                        }
                    }
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: Metrics.spacingSm

                    Text {
                        text: root.afterLabel
                        color: Colors.mutedForeground
                        font: Theme.fontLabel
                        textFormat: Text.PlainText
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        Layout.preferredHeight: Math.min(160, afterTextLabel.implicitHeight + Metrics.spacingMd * 2)
                        radius: Metrics.radiusSm
                        color: Colors.card
                        border.width: afterTextFlickable.activeFocus ? Metrics.focusRingWidth : Metrics.borderWidth
                        border.color: afterTextFlickable.activeFocus ? Colors.foreground : Colors.border
                        clip: true

                        Flickable {
                            id: afterTextFlickable

                            anchors.fill: parent
                            anchors.margins: Metrics.spacingMd
                            contentWidth: width
                            contentHeight: afterTextLabel.implicitHeight
                            interactive: contentHeight > height
                            activeFocusOnTab: contentHeight > height
                            clip: true
                            Accessible.role: Accessible.Grouping
                            Accessible.name: root.afterLabel
                            Accessible.description: qsTr("SCROLLABLE TEXT. USE THE ARROW KEYS, PAGE UP, PAGE DOWN, HOME, AND END TO READ IT.")
                            Accessible.focusable: activeFocusOnTab
                            Keys.onPressed: function(event) {
                                event.accepted = root.scrollContent(afterTextFlickable, event.key)
                            }

                            Text {
                                id: afterTextLabel

                                width: parent.width
                                text: root.afterText.length > 0 ? root.afterText : qsTr("NO SELECTED TEXT")
                                color: Colors.foreground
                                font: Theme.fontBody
                                wrapMode: Text.Wrap
                                textFormat: Text.PlainText
                            }
                        }
                    }
                }
            }

            Text {
                Layout.fillWidth: true
                visible: !root.hasImages && !root.hasText
                text: qsTr("NO STORED OR SELECTED IMAGE TO COMPARE.")
                color: Colors.mutedForeground
                font: Theme.fontBody
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
            }

            Text {
                Layout.fillWidth: true
                text: qsTr("GENERATED PREVIEWS AND THUMBNAILS ARE NOT AVAILABLE: THE CURRENT BACKEND HAS NO GENERATION ENDPOINT, SO ONLY STORED AND LOCALLY SELECTED IMAGES ARE COMPARED HERE.")
                color: Colors.mutedForeground
                font: Theme.fontSmall
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: Metrics.spacingSm

                Item {
                    Layout.fillWidth: true
                }

                SecondaryButton {
                    text: qsTr("CLOSE")
                    accessibleName: qsTr("CLOSE")
                    onClicked: root.dismiss()
                }

                PrimaryButton {
                    text: qsTr("USE SELECTED IMAGE")
                    visible: root.afterSource.toString().length > 0
                    enabled: root.afterSource.toString().length > 0
                    accessibleName: qsTr("USE THE SELECTED IMAGE FOR THE PRESET")
                    onClicked: root.acceptImage()
                }
            }
        }
    }
}
