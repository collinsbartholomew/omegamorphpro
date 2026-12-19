pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import OmegaMorph

FocusScope {
    id: root

    property string label: ""
    property string placeholder: ""
    property string value: ""
    property var options: []
    property string optionSuffix: ""
    property bool selection: false
    property bool multiline: false
    property bool emailInput: false
    property int controlHeight: multiline ? 120 : Platform.mobile ? Metrics.minimumTouchTarget : Metrics.inputHeight
    property string errorText: ""

    signal edited(string value)
    signal accepted()

    function updateValue(newValue) {
        if (root.value === newValue)
            return
        root.value = newValue
        root.edited(newValue)
    }

    function focusInput() {
        if (root.selection)
            combo.forceActiveFocus()
        else if (root.multiline)
            textArea.forceActiveFocus()
        else
            textField.forceActiveFocus()
    }

    implicitWidth: Metrics.fieldWidth
    implicitHeight: column.implicitHeight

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
            Accessible.ignored: true
            textFormat: Text.PlainText
        }

        Item {
            width: parent.width
            height: root.controlHeight

            TextField {
                id: textField

                objectName: "textInput"
                anchors.fill: parent
                visible: !root.selection && !root.multiline
                enabled: root.enabled
                text: root.value
                placeholderText: root.placeholder
                inputMethodHints: root.emailInput ? Qt.ImhEmailCharactersOnly : Qt.ImhNone
                error: root.errorText.length > 0
                Accessible.role: Accessible.EditableText
                Accessible.name: root.label
                Accessible.description: root.errorText
                onTextEdited: root.updateValue(text)
                onAccepted: root.accepted()
            }

            ScrollView {
                id: areaScroll

                objectName: "areaScroll"
                anchors.fill: parent
                visible: root.multiline
                enabled: root.enabled
                hoverEnabled: true
                clip: true
                contentWidth: width
                contentHeight: textArea.height
                ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
                ScrollBar.vertical: StyledScrollBar {}

                background: Rectangle {
                    color: !root.enabled ? Colors.surfaceDisabled
                            : textArea.activeFocus ? Colors.surfaceFocus
                            : areaScroll.hovered ? Colors.surfaceHover
                            : Colors.card
                    border.width: Metrics.borderWidth
                    border.color: !root.enabled ? Colors.disabledBorder
                                : root.errorText.length > 0 ? Colors.destructive
                                : textArea.activeFocus ? Colors.focusRingStrong
                                : areaScroll.hovered ? Colors.borderStrong
                                : Colors.inputBorder
                    radius: Metrics.radiusField
                }

                TextArea {
                    id: textArea

                    objectName: "textArea"
                    width: areaScroll.width
                    height: Math.max(areaScroll.availableHeight, implicitHeight)
                    text: root.value
                    placeholderText: ""
                    color: root.enabled ? Colors.foreground : Colors.textDisabled
                    selectionColor: Colors.selectionBackground
                    selectedTextColor: Colors.selectionForeground
                    selectByMouse: true
                    wrapMode: TextArea.Wrap
                    font: Theme.fontBody
                    padding: Metrics.spacingMd
                    rightPadding: Metrics.spacingMd + Metrics.scrollBarSize
                    background: Item {
                        Text {
                            x: textArea.leftPadding
                            y: textArea.topPadding
                            width: Math.max(0, textArea.width - textArea.leftPadding - textArea.rightPadding)
                            visible: textArea.length === 0 && textArea.preeditText.length === 0
                            text: root.placeholder
                            color: Colors.mutedForeground
                            font: Theme.fontBody
                            wrapMode: Text.Wrap
                            textFormat: Text.PlainText
                            Accessible.ignored: true
                        }
                    }
                    Accessible.role: Accessible.EditableText
                    Accessible.name: root.label
                    Accessible.description: root.errorText
                    Accessible.editable: root.enabled && !textArea.readOnly
                    Accessible.readOnly: textArea.readOnly
                    onTextEdited: root.updateValue(text)
                }
            }

            Rectangle {
                anchors.centerIn: areaScroll
                width: areaScroll.width + 2 * Metrics.focusRingOffset + Metrics.focusRingWidth
                height: areaScroll.height + 2 * Metrics.focusRingOffset + Metrics.focusRingWidth
                radius: Metrics.radiusField + Metrics.focusRingOffset + Metrics.focusRingWidth
                color: Colors.transparent
                border.width: Metrics.focusRingWidth
                border.color: Colors.focusRingStrong
                visible: root.multiline && textArea.activeFocus && root.enabled
            }

            ComboBox {
                id: combo

                objectName: "combo"
                anchors.fill: parent
                visible: root.selection
                enabled: root.enabled
                hoverEnabled: true
                model: root.options
                currentIndex: root.options.indexOf(root.value)
                displayText: root.value.length > 0 ? root.value + root.optionSuffix : root.placeholder
                Accessible.role: Accessible.ComboBox
                Accessible.name: root.label
                Accessible.description: root.errorText
                onActivated: index => root.updateValue(root.options[index])

                contentItem: Text {
                    leftPadding: Metrics.spacingMd
                    rightPadding: Metrics.spacing3xl
                    text: combo.displayText
                    color: !combo.enabled ? Colors.textDisabled
                            : root.value.length > 0 ? Colors.foreground : Colors.mutedForeground
                    font: Theme.fontBody
                    verticalAlignment: Text.AlignVCenter
                    elide: Text.ElideRight
                    textFormat: Text.PlainText
                }

                indicator: Text {
                    x: combo.width - width - Metrics.spacingMd
                    anchors.verticalCenter: parent.verticalCenter
                    text: "▾"
                    color: combo.enabled ? Colors.mutedForeground : Colors.textDisabled
                    font: Theme.fontBody
                    textFormat: Text.PlainText
                }

                background: Rectangle {
                    color: !combo.enabled ? Colors.surfaceDisabled
                            : combo.activeFocus ? Colors.surfaceFocus
                            : combo.hovered ? Colors.surfaceHover
                            : Colors.card
                    border.width: Metrics.borderWidth
                    border.color: !combo.enabled ? Colors.disabledBorder
                                : root.errorText.length > 0 ? Colors.destructive
                                : combo.activeFocus ? Colors.focusRingStrong
                                : combo.hovered ? Colors.borderStrong
                                : Colors.inputBorder
                    radius: Metrics.radiusField
                }

                delegate: ItemDelegate {
                    id: optionDelegate

                    required property string modelData
                    required property int index

                    width: combo.width - Metrics.spacingSm * 2
                    height: Platform.mobile ? Metrics.minimumTouchTarget : Metrics.rowHeightCompact
                    highlighted: combo.highlightedIndex === index

                    contentItem: Text {
                        text: optionDelegate.modelData + root.optionSuffix
                        color: Colors.foreground
                        font: Theme.fontBody
                        elide: Text.ElideRight
                        verticalAlignment: Text.AlignVCenter
                        textFormat: Text.PlainText
                    }

                    background: Rectangle {
                        color: optionDelegate.highlighted || optionDelegate.index === combo.currentIndex ? Colors.secondary : Colors.popover
                        radius: Metrics.radiusSm
                    }
                }

                popup: Popup {
                    id: comboPopup

                    y: combo.height + Metrics.spacingXs
                    width: combo.width
                    // No popupMaxHeight token exists yet; the cap stays literal.
                    implicitHeight: Math.min(contentItem.implicitHeight + topPadding + bottomPadding, 280)
                    padding: Metrics.spacingXs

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
                    }
                }
            }

            Rectangle {
                objectName: "comboFocusRing"
                anchors.centerIn: combo
                width: combo.width + 2 * Metrics.focusRingOffset + Metrics.focusRingWidth
                height: combo.height + 2 * Metrics.focusRingOffset + Metrics.focusRingWidth
                radius: Metrics.radiusField + Metrics.focusRingOffset + Metrics.focusRingWidth
                color: Colors.transparent
                border.width: Metrics.focusRingWidth
                border.color: Colors.focusRingStrong
                visible: root.selection && combo.activeFocus && root.enabled
            }
        }

        Text {
            width: parent.width
            visible: root.errorText.length > 0
            text: root.errorText
            color: Colors.destructive
            font: Theme.fontSmall
            wrapMode: Text.WordWrap
            Accessible.role: Accessible.AlertMessage
            Accessible.name: root.errorText
            textFormat: Text.PlainText
        }
    }
}
