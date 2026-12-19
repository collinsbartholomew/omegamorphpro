pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import OmegaMorph

FocusScope {
    id: root

    property string label: ""
    property var options: []
    property var selectedValues: []
    property string errorText: ""

    function toggleValue(value) {
        if (root.options.indexOf(value) < 0)
            return
        var values = root.selectedValues.slice(0)
        var index = values.indexOf(value)
        if (index >= 0)
            values.splice(index, 1)
        else
            values.push(value)
        root.selectedValues = values
    }

    function focusInput() {
        if (optionRepeater.count > 0)
            optionRepeater.itemAt(0).forceActiveFocus()
    }

    implicitWidth: Metrics.multiSelectWidth
    implicitHeight: column.implicitHeight

    Accessible.role: Accessible.Grouping
    Accessible.name: root.label
    Accessible.description: root.errorText
    Accessible.focusable: false

    onOptionsChanged: {
        root.selectedValues = root.selectedValues.filter(function(value) {
            return root.options.indexOf(value) >= 0
        })
    }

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
            textFormat: Text.PlainText
        }

        GridLayout {
            width: parent.width
            columns: root.width >= 400 ? 2 : 1
            columnSpacing: Metrics.spacingLg
            rowSpacing: Metrics.spacingMd

            Repeater {
                id: optionRepeater

                model: root.options

                CheckBox {
                    id: option

                    required property string modelData
                    required property int index

                    Layout.fillWidth: true
                    Layout.preferredHeight: Platform.mobile ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
                    enabled: root.enabled
                    checked: root.selectedValues.indexOf(modelData) >= 0
                    padding: 0
                    spacing: Metrics.spacingSm
                    Accessible.role: Accessible.CheckBox
                    Accessible.checkable: true
                    Accessible.checked: root.selectedValues.indexOf(modelData) >= 0
                    Accessible.name: modelData
                    onToggled: root.toggleValue(modelData)

                    indicator: Rectangle {
                        implicitWidth: Metrics.checkIndicatorSize
                        implicitHeight: Metrics.checkIndicatorSize
                        x: option.leftPadding
                        y: (option.height - height) / 2
                        color: option.checked ? Colors.accent : Colors.card
                        border.width: Metrics.borderWidth
                        border.color: option.activeFocus ? Colors.foreground : option.checked ? Colors.accent : Colors.inputBorder
                        radius: Metrics.radiusSm

                        Text {
                            anchors.centerIn: parent
                            visible: option.checked
                            text: "✓"
                            color: Colors.textOnAccent
                            font: Theme.fontSmall
                            textFormat: Text.PlainText
                        }
                    }

                    contentItem: Text {
                        leftPadding: option.indicator.width + option.spacing
                        text: option.modelData
                        color: Colors.foreground
                        font: Theme.fontBody
                        verticalAlignment: Text.AlignVCenter
                        elide: Text.ElideRight
                        textFormat: Text.PlainText
                    }

                    background: Item {}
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
            textFormat: Text.PlainText
        }
    }
}
