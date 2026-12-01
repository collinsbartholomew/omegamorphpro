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
    property int controlHeight: multiline ? 120 : Platform.mobile ? Metrics.minimumTouchTarget : 40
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

    implicitWidth: 220
    implicitHeight: column.implicitHeight

    Column {
        id: column

        width: parent.width
        spacing: Metrics.spacingSm

        Text {
            width: parent.width
            text: root.label
            color: Colors.foreground
            font: Theme.fontBody
            wrapMode: Text.WordWrap
            Accessible.ignored: true
        }

        Item {
            width: parent.width
            height: root.controlHeight

            TextField {
                id: textField

                anchors.fill: parent
                visible: !root.selection && !root.multiline
                enabled: root.enabled
                text: root.value
                placeholderText: root.placeholder
                placeholderTextColor: Colors.mutedForeground
                color: Colors.foreground
                selectionColor: Colors.accent
                selectedTextColor: Colors.textOnAccent
                selectByMouse: true
                font: Theme.fontBody
                leftPadding: Metrics.spacingMd
                rightPadding: Metrics.spacingMd
                verticalAlignment: TextInput.AlignVCenter
                inputMethodHints: root.emailInput ? Qt.ImhEmailCharactersOnly : Qt.ImhNone
                Accessible.role: Accessible.EditableText
                Accessible.name: root.label
                Accessible.description: root.errorText
                onTextEdited: root.updateValue(text)
                onAccepted: root.accepted()

                background: Rectangle {
                    color: Colors.card
                    border.width: 1
                    border.color: root.errorText.length > 0 ? Colors.destructive : textField.activeFocus ? Colors.focusRingStrong : Colors.inputBorder
                    radius: Metrics.radiusMd
                }
            }

            ScrollView {
                id: areaScroll

                anchors.fill: parent
                visible: root.multiline
                enabled: root.enabled
                clip: true
                contentWidth: width
                contentHeight: textArea.height
                ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
                ScrollBar.vertical: StyledScrollBar {}

                background: Rectangle {
                    color: Colors.card
                    border.width: 1
                    border.color: root.errorText.length > 0 ? Colors.destructive : textArea.activeFocus ? Colors.focusRingStrong : Colors.inputBorder
                    radius: Metrics.radiusMd
                }

                TextArea {
                    id: textArea

                    width: areaScroll.width
                    height: Math.max(areaScroll.availableHeight, implicitHeight)
                    text: root.value
                    placeholderText: ""
                    color: Colors.foreground
                    selectionColor: Colors.accent
                    selectedTextColor: Colors.textOnAccent
                    selectByMouse: true
                    wrapMode: TextArea.Wrap
                    font: Theme.fontBody
                    padding: Metrics.spacingMd
                    rightPadding: Metrics.spacingMd + 12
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
                    onTextEdited: root.updateValue(text)
                }
            }

            ComboBox {
                id: combo

                anchors.fill: parent
                visible: root.selection
                enabled: root.enabled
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
                    color: root.value.length > 0 ? Colors.foreground : Colors.mutedForeground
                    font: Theme.fontBody
                    verticalAlignment: Text.AlignVCenter
                    elide: Text.ElideRight
                }

                indicator: Text {
                    x: combo.width - width - Metrics.spacingMd
                    anchors.verticalCenter: parent.verticalCenter
                    text: "▾"
                    color: Colors.mutedForeground
                    font: Theme.fontBody
                }

                background: Rectangle {
                    color: Colors.card
                    border.width: 1
                    border.color: root.errorText.length > 0 ? Colors.destructive : combo.activeFocus ? Colors.focusRingStrong : Colors.inputBorder
                    radius: Metrics.radiusMd
                }

                delegate: ItemDelegate {
                    id: optionDelegate

                    required property string modelData
                    required property int index

                    width: combo.width - Metrics.spacingSm * 2
                    height: Platform.mobile ? Metrics.minimumTouchTarget : 38
                    highlighted: combo.highlightedIndex === index

                    contentItem: Text {
                        text: optionDelegate.modelData + root.optionSuffix
                        color: Colors.foreground
                        font: Theme.fontBody
                        elide: Text.ElideRight
                        verticalAlignment: Text.AlignVCenter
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
                        border.width: 1
                        radius: Metrics.radiusMd
                    }
                }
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
        }
    }
}
