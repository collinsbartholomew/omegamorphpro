import QtQuick
import "../workspace"

Item {
    id: root

    objectName: "lucyModelPage"
    readonly property var registry: content.registry
    property alias workspaceItem: workspace

    Accessible.role: Accessible.Grouping
    Accessible.name: workspace.title
    Accessible.description: workspace.description.length > 0 ? workspace.description : qsTr("Lucy live video editing workspace")
    Accessible.focusable: true

    function focusPage() {
        root.forceActiveFocus(Qt.OtherFocusReason)
    }

    LucyRegistry {
        id: content
    }

    ModelWorkspace {
        id: workspace

        anchors.fill: parent
        modelFamily: "lucy"
        registry: root.registry
        apiAboutComponent: Component {
            LucyDocumentationPanel {
            }
        }
    }
}
