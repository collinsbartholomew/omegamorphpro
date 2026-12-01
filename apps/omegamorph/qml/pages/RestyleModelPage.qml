import QtQuick
import "../workspace"

Item {
    id: root

    objectName: "restyleModelPage"
    readonly property var registry: content.registry
    property alias workspaceItem: workspace

    Accessible.role: Accessible.Grouping
    Accessible.name: workspace.title
    Accessible.description: workspace.description.length > 0 ? workspace.description : qsTr("Lucy video restyling workspace")
    Accessible.focusable: true

    function focusPage() {
        root.forceActiveFocus(Qt.OtherFocusReason)
    }

    RestyleRegistry {
        id: content
    }

    ModelWorkspace {
        id: workspace

        anchors.fill: parent
        modelFamily: "lucy-restyle"
        registry: root.registry
        apiAboutComponent: Component {
            RestyleDocumentationPanel {
            }
        }
    }
}
