pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Controls

FocusScope {
    id: root

    property string label: ""
    property var options: []
    property string selectedValue: "all"
    property bool available: false
    property string unavailableReason: ""
    property string detailText: ""
    property string accessibleName: root.label

    signal activated(string value)

    objectName: "usageFilter"
    implicitWidth: Metrics.contentWidthNarrow / 2
    implicitHeight: column.implicitHeight
    activeFocusOnTab: false

    Accessible.ignored: true

    function valueAt(index) {
        if (index < 0 || index >= options.length)
            return ""
        const option = options[index]
        if (option !== null && typeof option === "object") {
            if (option.value !== undefined)
                return String(option.value)
            if (option.id !== undefined)
                return String(option.id)
        }
        return String(option)
    }

    function labelAt(index) {
        if (index < 0 || index >= options.length)
            return ""
        const option = options[index]
        if (option !== null && typeof option === "object") {
            if (option.label !== undefined)
                return String(option.label)
            if (option.name !== undefined)
                return String(option.name)
        }
        return String(option)
    }

    function indexOfValue(value) {
        for (let index = 0; index < options.length; ++index) {
            if (valueAt(index) === String(value))
                return index
        }
        return -1
    }

    Column {
        id: column

        width: parent.width
        spacing: Metrics.spacingSm

        Text {
            width: parent.width
            text: root.label
            color: Colors.foreground
            font: Theme.fontLabel
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            Accessible.ignored: true
        }

        ComboBox {
            id: combo

            objectName: "usageFilterCombo"
            width: parent.width
            implicitHeight: Metrics.inputHeight
            model: root.options
            currentIndex: root.indexOfValue(root.selectedValue)
            displayText: currentIndex >= 0 ? root.labelAt(currentIndex) : ""
            enabled: root.available && root.options.length > 1
            focusPolicy: Qt.StrongFocus
            hoverEnabled: true
            opacity: enabled ? Theme.focusOpacity : Theme.disabledOpacity
            Accessible.role: Accessible.ComboBox
            Accessible.name: root.accessibleName
            Accessible.description: root.detailText.length > 0 ? root.detailText : root.unavailableReason
            Accessible.focusable: enabled
            onActivated: index => root.activated(root.valueAt(index))

            contentItem: Text {
                leftPadding: Metrics.fieldPaddingHorizontal
                rightPadding: Metrics.spacing3xl
                text: combo.displayText
                color: combo.enabled ? Colors.foreground : Colors.textMuted
                font: Theme.fontBody
                verticalAlignment: Text.AlignVCenter
                elide: Text.ElideRight
                textFormat: Text.PlainText
                Accessible.ignored: true
            }

            indicator: Text {
                x: combo.width - width - Metrics.fieldPaddingHorizontal
                anchors.verticalCenter: parent.verticalCenter
                text: "▾"
                color: Colors.mutedForeground
                font: Theme.fontBody
                Accessible.ignored: true
                textFormat: Text.PlainText
            }

            background: Rectangle {
                color: combo.enabled ? Colors.card : Colors.surfaceDisabled
                border.width: combo.activeFocus ? Metrics.focusRingWidth : Metrics.borderWidth
                border.color: combo.activeFocus ? Colors.focusRingStrong : combo.hovered && combo.enabled ? Colors.borderStrong : Colors.inputBorder
                radius: Metrics.radiusMd
                Accessible.ignored: true
            }

            delegate: ItemDelegate {
                id: optionDelegate

                required property var modelData
                required property int index

                width: combo.width - Metrics.spacingSm * 2
                height: Metrics.controlHeightMd
                highlighted: combo.highlightedIndex === index
                Accessible.name: root.labelAt(index)

                contentItem: Text {
                    text: root.labelAt(optionDelegate.index)
                    color: Colors.foreground
                    font: Theme.fontBody
                    elide: Text.ElideRight
                    verticalAlignment: Text.AlignVCenter
                    textFormat: Text.PlainText
                    Accessible.ignored: true
                }

                background: Rectangle {
                    color: optionDelegate.highlighted || optionDelegate.index === combo.currentIndex ? Colors.secondary : Colors.popover
                    radius: Metrics.radiusSm
                    Accessible.ignored: true
                }
            }

            popup: Popup {
                id: comboPopup

                y: combo.height + Metrics.spacingXs
                width: combo.width
                implicitHeight: Math.min(contentItem.implicitHeight + topPadding + bottomPadding, Metrics.spacing6xl * 3)
                padding: Metrics.spacingXs
                z: Theme.zPopover

                contentItem: ListView {
                    clip: true
                    implicitHeight: contentHeight
                    model: comboPopup.visible ? combo.delegateModel : null
                    currentIndex: combo.highlightedIndex
                    ScrollBar.vertical: StyledScrollBar {}
                }

                background: Rectangle {
                    color: Colors.popover
                    border.color: Colors.border
                    border.width: Metrics.borderWidth
                    radius: Metrics.radiusMd
                    Accessible.ignored: true
                }
            }
        }

        Text {
            width: parent.width
            visible: root.detailText.length > 0
            text: root.detailText
            color: Colors.mutedForeground
            font: Theme.fontSmall
            lineHeight: Theme.leadingNormal
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            Accessible.role: Accessible.StaticText
            Accessible.name: root.detailText
            Accessible.focusable: false
        }
    }
}
