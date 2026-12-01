import OmegaMorph
import QtQuick
import QtQuick.Controls

Item {
    id: root

    property string route: App.currentRoute
    property bool mobile: false
    property string homeLabel: qsTr("Welcome!")
    readonly property bool modelRoute: root.route.indexOf("/models/") === 0
    readonly property string currentLabel: root.labelForRoute(root.route)
    readonly property real targetHeight: root.mobile || Platform.mobile ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin

    signal navigateRequested(string route)

    function labelForRoute(route) {
        if (route === "/models/lucy")
            return qsTr("Lucy")
        if (route === "/models/lucy-vton")
            return qsTr("Virtual Try-On")
        if (route === "/models/lucy-restyle")
            return qsTr("Restyle")
        if (route === "/studio")
            return qsTr("Preset Studio")
        if (route === "/api-keys")
            return qsTr("API Keys")
        if (route === "/usage")
            return qsTr("Usage")
        if (route === "/billing")
            return qsTr("Billing")
        if (route === "/auth")
            return qsTr("Account")
        return root.homeLabel
    }

    implicitWidth: currentText.implicitWidth + (modelsLink.visible
            ? modelsLink.implicitWidth + separator.implicitWidth + 2 * crumbs.spacing : 0)
    implicitHeight: root.targetHeight
    height: implicitHeight
    clip: true
    Accessible.role: Accessible.Grouping
    Accessible.name: qsTr("Breadcrumb")

    Row {
        id: crumbs

        width: parent.width
        height: parent.height
        spacing: 6

        AbstractButton {
            id: modelsLink

            visible: root.modelRoute && !root.mobile
            implicitWidth: modelsText.implicitWidth
            implicitHeight: root.targetHeight
            width: implicitWidth
            height: implicitHeight
            hoverEnabled: true
            focusPolicy: Qt.StrongFocus
            Accessible.name: qsTr("Models")
            onClicked: root.navigateRequested("/")

            background: Rectangle {
                radius: Metrics.radiusXs
                color: Colors.transparent
                border.width: modelsLink.activeFocus ? 1 : 0
                border.color: Colors.mutedForeground
            }

            contentItem: Text {
                id: modelsText

                text: qsTr("Models")
                color: modelsLink.hovered || modelsLink.activeFocus ? Colors.foreground : Colors.mutedForeground
                font: Theme.fontBody
                verticalAlignment: Text.AlignVCenter
                elide: Text.ElideRight
                Accessible.ignored: true
            }
        }

        Text {
            id: separator

            visible: root.modelRoute && !root.mobile
            text: "›"
            color: Colors.mutedForeground
            font: Theme.fontBody
            verticalAlignment: Text.AlignVCenter
            Accessible.ignored: true
        }

        Text {
            id: currentText

            width: Math.min(implicitWidth, Math.max(0, root.width - x))
            height: parent.height
            text: root.currentLabel
            color: Colors.foreground
            font: Theme.fontBody
            verticalAlignment: Text.AlignVCenter
            elide: Text.ElideRight
            Accessible.name: text
            Accessible.description: qsTr("Current page")
        }
    }
}
