pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Controls
import QtQuick.Shapes

Rectangle {
    id: root

    property string route: App.currentRoute
    property var profile: Auth.profile
    property real credits: Billing.totalCredits
    property bool authenticated: Auth.authenticated
    property bool authPending: !Auth.ready
    property bool compact: root.width < Metrics.mobileBreakpoint
    property alias accountMenuControl: accountMenu
    property alias creditBalanceControl: headerCredits
    readonly property string profileName: valueFromProfile(["display_name", "displayName", "name", "full_name"])
    readonly property var breadcrumbItems: buildBreadcrumbs(root.route, root.profileName, root.authenticated)

    objectName: "appHeader"
    implicitHeight: Metrics.headerHeight
    height: implicitHeight
    color: Colors.background

    Accessible.role: Accessible.ToolBar
    Accessible.name: qsTr("Application header")

    function valueFromProfile(keys) {
        if (root.profile === null || root.profile === undefined)
            return "";
        for (let index = 0; index < keys.length; ++index) {
            const value = root.profile[keys[index]];
            if (value !== null && value !== undefined && String(value).trim().length > 0)
                return String(value).trim();
        }
        return "";
    }

    function knownTitle(path, segment) {
        if (path === "/models/lucy")
            return qsTr("Lucy");
        if (path === "/models/lucy-restyle")
            return qsTr("Restyle");
        if (path === "/models/lucy-vton")
            return qsTr("Virtual Try-On");
        if (path === "/studio")
            return qsTr("Preset Studio");
        if (path === "/api-keys")
            return qsTr("API Keys");
        if (path === "/usage")
            return qsTr("Usage");
        if (path === "/billing")
            return qsTr("Billing");
        if (path === "/auth")
            return qsTr("Account");
        if (segment === "models")
            return qsTr("Models");
        const words = segment.split("-");
        let label = "";
        for (let index = 0; index < words.length; ++index) {
            if (words[index].length === 0)
                continue;
            if (label.length > 0)
                label += " ";
            label += words[index].charAt(0).toUpperCase() + words[index].slice(1);
        }
        return label;
    }

    function buildBreadcrumbs(route, profileName, authenticated) {
        const trimmedName = String(profileName).trim();
        const firstName = authenticated && trimmedName.length > 0 ? trimmedName.split(/\s+/)[0] : "";
        const welcome = firstName.length > 0 ? qsTr("Welcome back, %1").arg(firstName) : qsTr("Welcome!");
        const segments = String(route).split("/").filter(function(segment) {
            return segment.length > 0;
        });
        if (segments.length === 0)
            return [{ label: welcome, href: "/", isLast: true }];
        let items = [];
        for (let index = 0; index < segments.length; ++index) {
            const path = "/" + segments.slice(0, index + 1).join("/");
            const last = index === segments.length - 1;
            const href = path === "/models" || path === "/playground" ? "/" : path;
            items.push({
                label: last && href === "/" ? welcome : root.knownTitle(path, segments[index]),
                href: href,
                isLast: last
            });
        }
        return items;
    }

    Button {
        id: mobileSidebarButton

        objectName: "mobileSidebarButton"
        anchors.left: parent.left
        anchors.leftMargin: 12
        anchors.verticalCenter: parent.verticalCenter
        visible: root.compact
        width: root.compact ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
        height: root.compact ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
        padding: 0
        focusPolicy: Qt.StrongFocus

        Accessible.name: qsTr("Toggle Sidebar")
        Accessible.expandable: true
        Accessible.expanded: App.mobileSidebarOpen

        contentItem: Shape {
            anchors.centerIn: parent
            width: 16
            height: 16
            transform: Scale {
                xScale: 16 / 24
                yScale: 16 / 24
            }

            ShapePath {
                strokeColor: mobileSidebarButton.hovered || mobileSidebarButton.activeFocus ? Colors.primary : Colors.foreground
                strokeWidth: 2
                fillColor: Colors.transparent
                capStyle: ShapePath.RoundCap
                joinStyle: ShapePath.RoundJoin

                PathSvg {
                    path: "M5 3 H19 A2 2 0 0 1 21 5 V19 A2 2 0 0 1 19 21 H5 A2 2 0 0 1 3 19 V5 A2 2 0 0 1 5 3 M9 3 V21"
                }
            }
        }

        background: Rectangle {
            radius: width / 2
            color: mobileSidebarButton.hovered || mobileSidebarButton.activeFocus ? Colors.secondary : Colors.transparent
            border.color: Colors.accent
            border.width: mobileSidebarButton.activeFocus ? 2 : 0
        }

        onClicked: App.toggleMobileSidebar()
    }

    Rectangle {
        id: mobileSeparator

        anchors.left: mobileSidebarButton.right
        anchors.leftMargin: 12
        anchors.verticalCenter: parent.verticalCenter
        visible: root.compact
        width: 1
        height: 16
        color: Colors.border

        Accessible.ignored: true
    }

    Row {
        id: breadcrumbs

        objectName: "breadcrumbs"
        anchors.left: root.compact ? mobileSeparator.right : parent.left
        anchors.leftMargin: root.compact ? 12 : Metrics.spacingLg
        anchors.right: accountArea.left
        anchors.rightMargin: Metrics.spacingLg
        anchors.verticalCenter: parent.verticalCenter
        height: root.compact ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
        spacing: 6
        clip: true

        Accessible.role: Accessible.Grouping
        Accessible.name: qsTr("Breadcrumb")

        Repeater {
            model: root.breadcrumbItems

            delegate: Row {
                id: breadcrumbDelegate

                required property int index
                required property var modelData

                height: root.compact ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
                spacing: 6
                visible: !(root.compact && breadcrumbDelegate.index === 0 && !breadcrumbDelegate.modelData.isLast)

                Button {
                    id: breadcrumbLink

                    visible: !breadcrumbDelegate.modelData.isLast
                    width: visible ? implicitWidth : 0
                    height: root.compact ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
                    implicitWidth: linkText.implicitWidth + breadcrumbLink.leftPadding + breadcrumbLink.rightPadding
                    padding: 2
                    text: breadcrumbDelegate.modelData.label
                    focusPolicy: Qt.StrongFocus

                    Accessible.name: text

                    contentItem: Text {
                        id: linkText

                        text: breadcrumbLink.text
                        color: breadcrumbLink.hovered || breadcrumbLink.activeFocus ? Colors.foreground : Colors.mutedForeground
                        font: Theme.fontBody
                        elide: Text.ElideRight
                        Accessible.ignored: true
                    }

                    background: Rectangle {
                        radius: Metrics.radiusSm
                        color: breadcrumbLink.hovered ? Colors.secondary : Colors.transparent
                        border.color: Colors.accent
                        border.width: breadcrumbLink.activeFocus ? 1 : 0
                    }

                    onClicked: App.navigateTo(breadcrumbDelegate.modelData.href)
                }

                Text {
                    visible: breadcrumbDelegate.modelData.isLast
                    width: visible ? Math.min(implicitWidth, Math.max(0, breadcrumbs.width - breadcrumbDelegate.x)) : 0
                    anchors.verticalCenter: parent.verticalCenter
                    text: breadcrumbDelegate.modelData.label
                    color: Colors.foreground
                    font: Theme.fontBody
                    elide: Text.ElideRight

                    Accessible.name: text
                    Accessible.description: qsTr("Current page")
                }

                Shape {
                    visible: !breadcrumbDelegate.modelData.isLast
                    width: visible ? 14 : 0
                    height: 14
                    anchors.verticalCenter: parent.verticalCenter
                    transform: Scale {
                        xScale: 14 / 24
                        yScale: 14 / 24
                    }

                    Accessible.ignored: true

                    ShapePath {
                        strokeColor: Colors.mutedForeground
                        strokeWidth: 2
                        fillColor: Colors.transparent
                        capStyle: ShapePath.RoundCap
                        joinStyle: ShapePath.RoundJoin

                        PathSvg {
                            path: "M9 18 L15 12 L9 6"
                        }
                    }
                }
            }
        }
    }

    Row {
        id: accountArea

        objectName: "accountArea"
        anchors.right: parent.right
        anchors.rightMargin: Metrics.spacingLg
        anchors.verticalCenter: parent.verticalCenter
        spacing: Metrics.spacingLg

        CreditBalance {
            id: headerCredits

            objectName: "headerCreditBalance"
            anchors.verticalCenter: parent.verticalCenter
            visible: root.authenticated && !root.authPending
            credits: root.credits
            maxWidth: root.compact ? 96 : 160
        }

        AccountMenu {
            id: accountMenu

            anchors.verticalCenter: parent.verticalCenter
            visible: root.authenticated && !root.authPending
            profile: root.profile
            credits: root.credits
            compact: root.compact
        }

        Rectangle {
            visible: root.authPending
            width: 36
            height: 36
            radius: Metrics.radiusFull
            color: Colors.secondary

            Accessible.ignored: true
        }

        Button {
            id: signInButton

            objectName: "signInButton"
            anchors.verticalCenter: parent.verticalCenter
            visible: !root.authenticated && !root.authPending
            implicitWidth: signInContent.implicitWidth + leftPadding + rightPadding
            implicitHeight: root.compact ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
            width: implicitWidth
            height: implicitHeight
            leftPadding: 12
            rightPadding: 4
            topPadding: 0
            bottomPadding: 0
            focusPolicy: Qt.StrongFocus

            Accessible.name: qsTr("Sign in")

            contentItem: Row {
                id: signInContent

                spacing: 4

                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: qsTr("Sign in")
                    color: Colors.foreground
                    font: Theme.fontBody

                    Accessible.ignored: true
                }

                Rectangle {
                    width: 28
                    height: 28
                    anchors.verticalCenter: parent.verticalCenter
                    radius: Metrics.radiusFull
                    color: Colors.transparent

                    Text {
                        anchors.centerIn: parent
                        text: "→"
                        color: Colors.foreground
                        font.family: Theme.fontFamilyBody
                        font.pixelSize: 16

                        Accessible.ignored: true
                    }
                }
            }

            background: Rectangle {
                radius: signInButton.height / 2
                color: signInButton.hovered || signInButton.activeFocus ? Colors.secondary : Colors.transparent
                border.color: signInButton.activeFocus ? Colors.accent : Colors.secondary
                border.width: signInButton.activeFocus ? 2 : 1
            }

            onClicked: App.openAuth()
        }
    }
}
