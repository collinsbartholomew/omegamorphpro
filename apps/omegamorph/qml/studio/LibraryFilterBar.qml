pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Layouts

ColumnLayout {
    id: root

    property string searchText: ""
    property string modelFilter: "all"
    property var availableModels: ["lucy", "lucy-restyle", "lucy-vton"]

    signal searchEdited(string text)
    signal modelSelected(string family)
    signal clearRequested()

    spacing: Metrics.spacingMd

    SearchField {
        id: searchField

        Layout.fillWidth: true
        Layout.preferredHeight: Metrics.inputHeight
        text: root.searchText
        placeholderText: qsTr("SEARCH ALL PRESETS...")
        maximumLength: 500
        accessibleName: qsTr("SEARCH PRESETS")
        accessibleDescription: qsTr("FILTER THE CURRENT PRESET TAB BY NAME, PROMPT, OR LOCAL NOTE")
        onTextEdited: root.searchEdited(text)
        onCleared: root.searchEdited("")
        Keys.onEscapePressed: function(event) {
            if (text.length > 0) {
                clear()
                root.searchEdited("")
                event.accepted = true
            } else {
                event.accepted = false
            }
        }
    }

    RowLayout {
        Layout.fillWidth: true
        spacing: Metrics.spacingMd

        Text {
            text: qsTr("MODEL")
            color: Colors.mutedForeground
            font: Theme.fontSmall
            Accessible.ignored: true
            textFormat: Text.PlainText
        }

        LibraryFamilyFilter {
            Layout.fillWidth: true
            families: ["all"].concat(root.availableModels)
            currentFamily: root.modelFilter
            onFamilySelected: function(family) {
                root.modelSelected(family)
            }
        }
    }
}
