import OmegaMorph
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Shapes

Rectangle {
    id: root

    property string currentRoute
    property bool collapsed
    property bool mobile: false

    signal closeRequested()

    function isActive(route) {
        return root.currentRoute === route || route !== "/" && root.currentRoute.indexOf(route + "/") === 0
    }

    function navigate(route) {
        App.navigateTo(route)
        if (root.mobile)
            root.closeRequested()
    }

    function openLocalDialog(id) {
        App.openDialog(id)
    }

    function focusInitialItem() {
        const item = root.collapsed ? expandButton : homeButton
        if (item.visible && item.enabled)
            item.forceActiveFocus(Qt.OtherFocusReason)
    }

    implicitWidth: root.collapsed ? Metrics.sidebarCollapsedWidth : Metrics.sidebarWidth
    width: implicitWidth
    color: Colors.sidebar
    onCollapsedChanged: {
        if (root.mobile || !root.Window.window)
            return
        const focusItem = root.Window.window.activeFocusItem
        if (focusItem === collapseButton || focusItem === expandButton)
            homeButton.forceActiveFocus(Qt.OtherFocusReason)
    }
    Accessible.role: Accessible.Grouping
    Accessible.name: qsTr("Navigation")

    Item {
        id: brandHeader

        anchors.top: parent.top
        anchors.left: parent.left
        anchors.right: parent.right
        height: Metrics.headerHeight + (root.collapsed ? Metrics.dividerHeight : 0)

        AbstractButton {
            id: homeButton

            anchors.left: parent.left
            anchors.leftMargin: root.collapsed ? 0 : Metrics.spacingMd
            anchors.right: root.collapsed ? parent.right : collapseButton.left
            anchors.rightMargin: root.collapsed ? 0 : Metrics.spacingSm
            anchors.verticalCenter: parent.verticalCenter
            height: root.mobile || Platform.mobile ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
            hoverEnabled: true
            focusPolicy: Qt.StrongFocus
            KeyNavigation.backtab: root.mobile ? contactNavigationItem : null
            Accessible.role: Accessible.Button
            Accessible.name: qsTr("OmegaMorph")
            Keys.onReturnPressed: function(event) {
                if (!event.isAutoRepeat && homeButton.enabled)
                    homeButton.clicked();
                event.accepted = homeButton.enabled;
            }
            Keys.onEnterPressed: function(event) {
                if (!event.isAutoRepeat && homeButton.enabled)
                    homeButton.clicked();
                event.accepted = homeButton.enabled;
            }
            onClicked: root.navigate("/")

            background: Rectangle {
                radius: Metrics.radiusSm
                color: Colors.transparent
                border.width: homeButton.activeFocus ? Metrics.borderWidth : 0
                border.color: Colors.mutedForeground
            }

            contentItem: Text {
                text: root.collapsed ? qsTr("OM") : qsTr("OmegaMorph")
                color: root.collapsed ? Colors.accent : homeButton.hovered ? Colors.primary : Colors.foreground
                font.family: Theme.fontFamilyBody
                font.pixelSize: root.collapsed ? Theme.fontSizeBodyLarge : Theme.fontSizeBody
                font.weight: Theme.fontWeightMedium
                horizontalAlignment: root.collapsed ? Text.AlignHCenter : Text.AlignLeft
                verticalAlignment: Text.AlignVCenter
                elide: Text.ElideRight
            }
        }

        AbstractButton {
            id: collapseButton

            visible: !root.collapsed
            anchors.right: parent.right
            anchors.rightMargin: Metrics.spacingMd
            anchors.verticalCenter: parent.verticalCenter
            width: root.mobile || Platform.mobile ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
            height: root.mobile || Platform.mobile ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
            hoverEnabled: true
            focusPolicy: Qt.StrongFocus
            Accessible.role: Accessible.Button
            Accessible.name: root.mobile ? qsTr("Close navigation") : qsTr("Collapse navigation")
            Keys.onReturnPressed: function(event) {
                if (!event.isAutoRepeat && collapseButton.enabled)
                    collapseButton.clicked();
                event.accepted = collapseButton.enabled;
            }
            Keys.onEnterPressed: function(event) {
                if (!event.isAutoRepeat && collapseButton.enabled)
                    collapseButton.clicked();
                event.accepted = collapseButton.enabled;
            }
            onClicked: root.mobile ? root.closeRequested() : App.toggleSidebar()

            background: Rectangle {
                radius: Metrics.radiusFull
                color: collapseButton.down ? Colors.secondary : Colors.transparent
                border.width: Metrics.borderWidth
                border.color: collapseButton.activeFocus ? Colors.mutedForeground : Colors.border
            }

            contentItem: Item {
                Shape {
                    anchors.centerIn: parent
                    width: Metrics.iconXs
                    height: Metrics.iconXs
                    asynchronous: false
                    vendorExtensionsEnabled: false

                    ShapePath {
                        scale: Qt.size(Metrics.iconXs / 13.2, Metrics.iconXs / 11.7)
                        strokeColor: collapseButton.hovered || collapseButton.activeFocus ? Colors.foreground : Colors.mutedForeground
                        strokeWidth: Metrics.iconStroke
                        fillColor: Colors.transparent
                        capStyle: ShapePath.RoundCap
                        PathSvg {
                            path: "M2.85 3.6H3.6 M2.85 5.85H3.6 M5.85 0.6V11.1 M3.6 0.6H9.6A3 3 0 0 1 12.6 3.6V8.1A3 3 0 0 1 9.6 11.1H3.6A3 3 0 0 1 0.6 8.1V3.6A3 3 0 0 1 3.6 0.6Z"
                        }
                    }
                }
            }
        }

        Rectangle {
            visible: root.collapsed
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            height: Metrics.dividerHeight
            color: Colors.border
        }
    }

    Flickable {
        id: navigationFlickable

        anchors.top: brandHeader.bottom
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: footer.top
        clip: true
        contentWidth: width
        contentHeight: navigationColumn.implicitHeight
        flickableDirection: Flickable.VerticalFlick
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height
        activeFocusOnTab: interactive
        focusPolicy: activeFocusOnTab ? Qt.StrongFocus : Qt.NoFocus

        Accessible.focusable: activeFocusOnTab

        Keys.onUpPressed: function(event) {
            contentY = Math.max(0, contentY - Metrics.minimumTouchTarget)
            event.accepted = interactive
        }
        Keys.onDownPressed: function(event) {
            contentY = Math.max(0, Math.min(contentHeight - height, contentY + Metrics.minimumTouchTarget))
            event.accepted = interactive
        }

        ColumnLayout {
            id: navigationColumn

            width: navigationFlickable.width
            spacing: Metrics.spacingNone

            Item {
                visible: root.collapsed
                Layout.fillWidth: true
                Layout.preferredHeight: visible ? Metrics.controlHeightMd : 0

                AbstractButton {
                    id: expandButton

                    anchors.horizontalCenter: parent.horizontalCenter
                    anchors.top: parent.top
                    anchors.topMargin: Metrics.spacingSm
                    width: Metrics.desktopTargetMin
                    height: Metrics.desktopTargetMin
                    hoverEnabled: true
                    focusPolicy: Qt.StrongFocus
                    Accessible.role: Accessible.Button
                    Accessible.name: qsTr("Expand navigation")
                    Keys.onReturnPressed: function(event) {
                        if (!event.isAutoRepeat && expandButton.enabled)
                            expandButton.clicked();
                        event.accepted = expandButton.enabled;
                    }
                    Keys.onEnterPressed: function(event) {
                        if (!event.isAutoRepeat && expandButton.enabled)
                            expandButton.clicked();
                        event.accepted = expandButton.enabled;
                    }
                    onClicked: App.toggleSidebar()

                    background: Rectangle {
                        radius: Metrics.radiusFull
                        color: expandButton.down ? Colors.secondary : Colors.transparent
                        border.width: Metrics.borderWidth
                        border.color: expandButton.activeFocus ? Colors.mutedForeground : Colors.border
                    }

                    contentItem: Item {
                        Shape {
                            anchors.centerIn: parent
                            width: Metrics.iconXs
                            height: Metrics.iconXs
                            asynchronous: false
                            vendorExtensionsEnabled: false

                            ShapePath {
                                strokeColor: expandButton.hovered || expandButton.activeFocus ? Colors.foreground : Colors.mutedForeground
                                strokeWidth: Metrics.iconStroke
                                fillColor: Colors.transparent
                                capStyle: ShapePath.RoundCap
                                joinStyle: ShapePath.RoundJoin
                                PathSvg { path: "M3 2H9A2 2 0 0 1 11 4V10A2 2 0 0 1 9 12H3A2 2 0 0 1 1 10V4A2 2 0 0 1 3 2Z M6 2V12 M2 5H3 M2 8H3" }
                            }
                        }
                    }
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                spacing: root.collapsed ? Metrics.spacingSm : Metrics.spacingXs

                NavigationItem {
                    title: qsTr("Home")
                    collapsedTitle: qsTr("Home")
                    iconName: "home"
                    active: root.isActive("/")
                    collapsed: root.collapsed
                    mobile: root.mobile
                    Layout.fillWidth: true
                    Layout.leftMargin: root.collapsed ? Metrics.spacingSm : Metrics.spacingMd
                    Layout.rightMargin: root.collapsed ? Metrics.spacingSm : Metrics.spacingMd
                    onClicked: root.navigate("/")
                }

                NavigationItem {
                    title: qsTr("Preset Studio")
                    collapsedTitle: qsTr("Presets")
                    iconName: "studio"
                    active: root.isActive("/studio")
                    collapsed: root.collapsed
                    mobile: root.mobile
                    Layout.fillWidth: true
                    Layout.leftMargin: root.collapsed ? Metrics.spacingSm : Metrics.spacingMd
                    Layout.rightMargin: root.collapsed ? Metrics.spacingSm : Metrics.spacingMd
                    onClicked: root.navigate("/studio")
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                Layout.topMargin: root.collapsed ? Metrics.spacingSm : Metrics.spacingMd
                spacing: Metrics.spacingNone

                Text {
                    visible: !root.collapsed
                    text: qsTr("MODELS")
                    color: Colors.mutedForeground
                    font: Theme.fontSmall
                    Layout.fillWidth: true
                    Layout.leftMargin: Metrics.spacingMd
                    Layout.rightMargin: Metrics.spacingMd
                    Layout.bottomMargin: Metrics.spacingSm
                    Accessible.ignored: true
                }

                NavigationItem {
                    title: qsTr("Lucy")
                    collapsedTitle: qsTr("Lucy")
                    iconName: "lucy"
                    active: root.isActive("/models/lucy")
                    collapsed: root.collapsed
                    mobile: root.mobile
                    Layout.fillWidth: true
                    Layout.leftMargin: root.collapsed ? Metrics.spacingSm : Metrics.spacingMd
                    Layout.rightMargin: root.collapsed ? Metrics.spacingSm : Metrics.spacingMd
                    onClicked: root.navigate("/models/lucy")
                }

                NavigationItem {
                    title: qsTr("Virtual Try-On")
                    collapsedTitle: qsTr("VTON")
                    iconName: "tryon"
                    active: root.isActive("/models/lucy-vton")
                    collapsed: root.collapsed
                    mobile: root.mobile
                    Layout.fillWidth: true
                    Layout.leftMargin: root.collapsed ? Metrics.spacingSm : Metrics.spacingMd
                    Layout.rightMargin: root.collapsed ? Metrics.spacingSm : Metrics.spacingMd
                    onClicked: root.navigate("/models/lucy-vton")
                }

                NavigationItem {
                    title: qsTr("Restyle")
                    collapsedTitle: qsTr("Restyle")
                    iconName: "restyle"
                    active: root.isActive("/models/lucy-restyle")
                    collapsed: root.collapsed
                    mobile: root.mobile
                    Layout.fillWidth: true
                    Layout.leftMargin: root.collapsed ? Metrics.spacingSm : Metrics.spacingMd
                    Layout.rightMargin: root.collapsed ? Metrics.spacingSm : Metrics.spacingMd
                    onClicked: root.navigate("/models/lucy-restyle")
                }
            }
        }
    }

    Rectangle {
        id: footer

        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: footerColumn.implicitHeight + Metrics.spacingXl
        color: Colors.sidebar

        ColumnLayout {
            id: footerColumn

            anchors.fill: parent
            anchors.margins: Metrics.spacingMd
            anchors.leftMargin: root.collapsed ? Metrics.spacingSm : Metrics.spacingMd
            anchors.rightMargin: root.collapsed ? Metrics.spacingSm : Metrics.spacingMd
            spacing: root.collapsed ? Metrics.spacingSm : 0

            NavigationItem {
                title: qsTr("API Keys")
                collapsedTitle: qsTr("Keys")
                iconName: "api-keys"
                active: root.isActive("/api-keys")
                collapsed: root.collapsed
                mobile: root.mobile
                compact: true
                Layout.fillWidth: true
                onClicked: root.navigate("/api-keys")
            }

            NavigationItem {
                title: qsTr("Usage")
                collapsedTitle: qsTr("Usage")
                iconName: "usage"
                active: root.isActive("/usage")
                collapsed: root.collapsed
                mobile: root.mobile
                compact: true
                Layout.fillWidth: true
                onClicked: root.navigate("/usage")
            }

            NavigationItem {
                title: qsTr("Billing")
                collapsedTitle: qsTr("Billing")
                iconName: "billing"
                active: root.isActive("/billing")
                collapsed: root.collapsed
                mobile: root.mobile
                compact: true
                Layout.fillWidth: true
                onClicked: root.navigate("/billing")
            }

            NavigationItem {
                title: qsTr("Documentation")
                collapsedTitle: qsTr("Docs")
                iconName: "documentation"
                collapsed: root.collapsed
                mobile: root.mobile
                compact: true
                Layout.fillWidth: true
                onClicked: root.openLocalDialog("documentation")
            }

            NavigationItem {
                id: contactNavigationItem

                title: qsTr("Contact us")
                collapsedTitle: qsTr("Contact")
                iconName: "contact"
                collapsed: root.collapsed
                mobile: root.mobile
                compact: true
                KeyNavigation.tab: root.mobile ? homeButton : null
                Layout.fillWidth: true
                onClicked: root.openLocalDialog("contact")
            }
        }
    }
}
