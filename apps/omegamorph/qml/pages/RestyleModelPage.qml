import QtQuick
import "../workspace"

Item {
    id: root

    objectName: "restyleModelPage"
    readonly property var registry: content.registry
    property alias workspaceItem: workspace
    property alias batchComponent: workspace.batchComponent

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

    Connections {
        target: workspace

        function onSurfaceChangeRequested(surfaceName) {
            // The workspace drives App.setCurrentSurface itself.
        }

        function onVersionChangeRequested(versionId) {
            // The workspace drives App.setCurrentVersion itself; the page only
            // keeps the live session in sync.
            if (typeof Session.setModel === "function")
                Session.setModel(versionId)
        }

        function onBatchNavigationRequested(route) {
            const destination = String(route)
            if (destination.length > 0 && typeof App.navigateTo === "function")
                App.navigateTo(destination)
        }
    }
}
