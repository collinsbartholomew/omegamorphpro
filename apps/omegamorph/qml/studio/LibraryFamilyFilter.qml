pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Controls

Flow {
    id: root

    property var families: ["all", "lucy", "lucy-restyle", "lucy-vton"]
    property string currentFamily: "all"
    readonly property bool mirrored: Application.layoutDirection === Qt.RightToLeft
    readonly property int selectedIndex: {
        for (let index = 0; index < root.families.length; ++index) {
            if (String(root.families[index]) === root.currentFamily)
                return index
        }
        return -1
    }

    signal familySelected(string family)

    function labelFor(family) {
        if (family === "all")
            return qsTr("ALL MODELS")
        if (family === "lucy")
            return qsTr("LUCY")
        if (family === "lucy-restyle")
            return qsTr("RESTYLE")
        if (family === "lucy-vton")
            return qsTr("TRY-ON")
        return String(family)
    }

    function activateFamily(index) {
        if (index < 0 || index >= root.families.length)
            return false
        const button = filterRepeater.itemAt(index)
        if (!button || !button.enabled)
            return false
        root.familySelected(String(root.families[index]))
        button.forceActiveFocus()
        return true
    }

    function moveFamily(index, step) {
        const count = root.families.length
        if (count === 0)
            return false
        return root.activateFamily((index + step + count) % count)
    }

    function activateEdge(last) {
        return root.activateFamily(last ? root.families.length - 1 : 0)
    }

    spacing: Metrics.spacingSm

    Accessible.role: Accessible.PageTabList
    Accessible.name: qsTr("FILTER PRESETS BY MODEL FAMILY")
    Accessible.description: qsTr("USE THE LEFT AND RIGHT ARROW KEYS TO CHANGE THE MODEL FILTER. HOME AND END SELECT THE FIRST AND LAST FILTERS.")

    Repeater {
        id: filterRepeater

        model: root.families

        Button {
            id: filterButton

            required property var modelData
            required property int index

            implicitWidth: label.implicitWidth + Metrics.spacingXl
            implicitHeight: root.width < Metrics.mobileBreakpoint ? Metrics.minimumTouchTarget : Metrics.controlHeightMd
            padding: Metrics.spacingSm
            checkable: true
            checked: root.currentFamily === String(modelData)
            text: root.labelFor(String(modelData))
            font: Theme.fontButton
            focusPolicy: Qt.StrongFocus
            activeFocusOnTab: root.enabled && (checked || (root.selectedIndex < 0 && index === 0))
            enabled: root.enabled
            hoverEnabled: true
            Accessible.role: Accessible.PageTab
            Accessible.name: text
            Accessible.description: qsTr("%1 OF %2").arg(index + 1).arg(root.families.length)
            Accessible.checked: checked
            Accessible.selected: checked
            Accessible.focusable: enabled
            Keys.onLeftPressed: function(event) {
                event.accepted = root.moveFamily(index, root.mirrored ? 1 : -1)
            }
            Keys.onRightPressed: function(event) {
                event.accepted = root.moveFamily(index, root.mirrored ? -1 : 1)
            }
            Keys.onPressed: function(event) {
                if (event.key === Qt.Key_Home)
                    event.accepted = root.activateEdge(false)
                else if (event.key === Qt.Key_End)
                    event.accepted = root.activateEdge(true)
                else
                    event.accepted = false
            }
            onClicked: root.familySelected(String(modelData))

            Keys.onReturnPressed: function(event) {
                if (!event.isAutoRepeat && filterButton.enabled)
                    filterButton.clicked();
                event.accepted = filterButton.enabled;
            }
            Keys.onEnterPressed: function(event) {
                if (!event.isAutoRepeat && filterButton.enabled)
                    filterButton.clicked();
                event.accepted = filterButton.enabled;
            }

            background: Rectangle {
                radius: Metrics.radiusFull
                color: filterButton.checked ? Colors.secondary : filterButton.hovered ? Colors.mutedSurface : Colors.transparent
                border.width: filterButton.activeFocus ? Metrics.focusRingWidth : Metrics.borderWidth
                border.color: filterButton.activeFocus ? Colors.foreground : filterButton.checked ? Colors.inputBorder : Colors.border
            }

            contentItem: Text {
                id: label

                text: filterButton.text
                color: filterButton.checked ? Colors.foreground : Colors.mutedForeground
                font: filterButton.font
                horizontalAlignment: Text.AlignHCenter
                verticalAlignment: Text.AlignVCenter
                elide: Text.ElideRight
                Accessible.ignored: true
                textFormat: Text.PlainText
            }
        }
    }
}
