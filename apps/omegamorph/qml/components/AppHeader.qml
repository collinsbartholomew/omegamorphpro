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
    property bool mobileLayout: root.compact
    property alias accountMenuControl: accountMenu
    property alias creditBalanceControl: headerCredits
    readonly property string profileName: valueFromProfile(["display_name", "displayName", "name", "full_name"])
    readonly property var breadcrumbItems: buildBreadcrumbs(root.route, root.profileName, root.authenticated)

    objectName: "appHeader"
    implicitHeight: Metrics.headerHeight
    height: implicitHeight
    color: Colors.background

    // Reference chrome carries a hairline bottom edge (TitleBar/TopBar
    // border-b); keep the header anchored on the pure black canvas.
    Rectangle {
        objectName: "headerSeparator"

        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        height: Metrics.dividerHeight
        color: Colors.border

        Accessible.ignored: true
    }

    Accessible.role: Accessible.ToolBar
    Accessible.name: qsTr("APPLICATION HEADER")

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
            return qsTr("LUCY");
        if (path === "/models/lucy-restyle")
            return qsTr("RESTYLE");
        if (path === "/models/lucy-vton")
            return qsTr("VIRTUAL TRY-ON");
        if (path === "/studio")
            return qsTr("PRESET STUDIO");
        if (path === "/api-keys")
            return qsTr("API KEYS");
        if (path === "/usage")
            return qsTr("USAGE");
        if (path === "/billing")
            return qsTr("BILLING");
        if (path === "/auth")
            return qsTr("ACCOUNT");
        if (segment === "models")
            return qsTr("MODELS");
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
        const welcome = firstName.length > 0 ? qsTr("WELCOME BACK, %1").arg(firstName) : qsTr("WELCOME!");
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
        anchors.leftMargin: Metrics.spacingMd
        anchors.verticalCenter: parent.verticalCenter
        visible: root.mobileLayout
        width: root.compact ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
        height: root.compact ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
        padding: 0
        focusPolicy: Qt.StrongFocus

        Accessible.role: Accessible.Button
        Accessible.name: qsTr("TOGGLE SIDEBAR")
        Accessible.expandable: true
        Accessible.expanded: App.mobileSidebarOpen

        Keys.onReturnPressed: function(event) {
            if (!event.isAutoRepeat && mobileSidebarButton.enabled)
                mobileSidebarButton.clicked();
            event.accepted = mobileSidebarButton.enabled;
        }
        Keys.onEnterPressed: function(event) {
            if (!event.isAutoRepeat && mobileSidebarButton.enabled)
                mobileSidebarButton.clicked();
            event.accepted = mobileSidebarButton.enabled;
        }

        contentItem: Icon {
            anchors.centerIn: parent
            name: "sidebar"
            size: Metrics.iconSm
            color: mobileSidebarButton.hovered || mobileSidebarButton.activeFocus ? Colors.primary : Colors.foreground
            Accessible.ignored: true
        }

        background: Rectangle {
            radius: Metrics.radiusFull
            color: mobileSidebarButton.hovered || mobileSidebarButton.activeFocus ? Colors.secondary : Colors.transparent
            border.color: Colors.accent
            border.width: mobileSidebarButton.activeFocus ? Metrics.focusRingWidth : 0
        }

        onClicked: App.toggleMobileSidebar()
    }

    Rectangle {
        id: mobileSeparator

        anchors.left: mobileSidebarButton.right
        anchors.leftMargin: Metrics.spacingMd
        anchors.verticalCenter: parent.verticalCenter
        visible: root.mobileLayout
        width: Metrics.dividerHeight
        height: Metrics.iconSm
        color: Colors.border

        Accessible.ignored: true
    }

    Row {
        id: historyNav

        objectName: "historyNav"
        anchors.left: root.mobileLayout ? mobileSeparator.right : parent.left
        anchors.leftMargin: root.mobileLayout ? Metrics.spacingSm : Metrics.spacingLg
        anchors.verticalCenter: parent.verticalCenter
        spacing: Metrics.spacing2xs

        Button {
            id: headerBackButton

            objectName: "headerBackButton"
            implicitWidth: root.compact ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
            implicitHeight: root.compact ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
            width: implicitWidth
            height: implicitHeight
            padding: 0
            enabled: App.canGoBack === true
            focusPolicy: Qt.StrongFocus
            Accessible.role: Accessible.Button
            Accessible.name: qsTr("BACK")
            Keys.onReturnPressed: function(event) {
                if (!event.isAutoRepeat && headerBackButton.enabled)
                    headerBackButton.clicked();
                event.accepted = headerBackButton.enabled;
            }
            Keys.onEnterPressed: function(event) {
                if (!event.isAutoRepeat && headerBackButton.enabled)
                    headerBackButton.clicked();
                event.accepted = headerBackButton.enabled;
            }
            onClicked: App.goBack()

            contentItem: Icon {
                anchors.centerIn: parent
                name: "back"
                size: Metrics.iconMd
                color: headerBackButton.enabled
                       ? (headerBackButton.hovered || headerBackButton.activeFocus ? Colors.foreground : Colors.mutedForeground)
                       : Colors.textDim
                Accessible.ignored: true
            }

            background: Rectangle {
                radius: Metrics.radiusFull
                color: headerBackButton.hovered || headerBackButton.activeFocus ? Colors.secondary : Colors.transparent
                border.color: Colors.accent
                border.width: headerBackButton.activeFocus ? Metrics.focusRingWidth : 0
            }
        }

        Button {
            id: headerForwardButton

            objectName: "headerForwardButton"
            implicitWidth: root.compact ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
            implicitHeight: root.compact ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
            width: implicitWidth
            height: implicitHeight
            padding: 0
            enabled: App.canGoForward === true
            focusPolicy: Qt.StrongFocus
            Accessible.role: Accessible.Button
            Accessible.name: qsTr("FORWARD")
            Keys.onReturnPressed: function(event) {
                if (!event.isAutoRepeat && headerForwardButton.enabled)
                    headerForwardButton.clicked();
                event.accepted = headerForwardButton.enabled;
            }
            Keys.onEnterPressed: function(event) {
                if (!event.isAutoRepeat && headerForwardButton.enabled)
                    headerForwardButton.clicked();
                event.accepted = headerForwardButton.enabled;
            }
            onClicked: App.goForward()

            contentItem: Icon {
                anchors.centerIn: parent
                name: "forward"
                size: Metrics.iconMd
                color: headerForwardButton.enabled
                       ? (headerForwardButton.hovered || headerForwardButton.activeFocus ? Colors.foreground : Colors.mutedForeground)
                       : Colors.textDim
                Accessible.ignored: true
            }

            background: Rectangle {
                radius: Metrics.radiusFull
                color: headerForwardButton.hovered || headerForwardButton.activeFocus ? Colors.secondary : Colors.transparent
                border.color: Colors.accent
                border.width: headerForwardButton.activeFocus ? Metrics.focusRingWidth : 0
            }
        }
    }

    Row {
        id: breadcrumbs

        objectName: "breadcrumbs"
        anchors.left: historyNav.right
        anchors.leftMargin: Metrics.spacingMd
        anchors.right: accountArea.left
        anchors.rightMargin: Metrics.spacingLg
        anchors.verticalCenter: parent.verticalCenter
        height: root.compact ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
        spacing: Metrics.spacingSm
        clip: true

        Accessible.role: Accessible.Grouping
        Accessible.name: qsTr("BREADCRUMB")

        Repeater {
            model: root.breadcrumbItems

            delegate: Row {
                id: breadcrumbDelegate

                required property int index
                required property var modelData

                height: root.compact ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
                spacing: Metrics.spacingSm
                visible: !(root.compact && breadcrumbDelegate.index === 0 && !breadcrumbDelegate.modelData.isLast)

                Button {
                    id: breadcrumbLink

                    visible: !breadcrumbDelegate.modelData.isLast
                    width: visible ? implicitWidth : 0
                    height: root.compact ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
                    implicitWidth: linkText.implicitWidth + breadcrumbLink.leftPadding + breadcrumbLink.rightPadding
                    padding: Metrics.spacing2xs
                    text: breadcrumbDelegate.modelData.label
                    focusPolicy: Qt.StrongFocus

                    Accessible.role: Accessible.Button
                    Accessible.name: text
                    Keys.onReturnPressed: function(event) {
                        if (!event.isAutoRepeat && breadcrumbLink.enabled)
                            breadcrumbLink.clicked();
                        event.accepted = breadcrumbLink.enabled;
                    }
                    Keys.onEnterPressed: function(event) {
                        if (!event.isAutoRepeat && breadcrumbLink.enabled)
                            breadcrumbLink.clicked();
                        event.accepted = breadcrumbLink.enabled;
                    }

                    contentItem: Text {
                        id: linkText

                        text: breadcrumbLink.text
                        color: breadcrumbLink.hovered || breadcrumbLink.activeFocus ? Colors.foreground : Colors.mutedForeground
                        font: Theme.fontBody
                        elide: Text.ElideRight
                        Accessible.ignored: true
                        textFormat: Text.PlainText
                    }

                    background: Rectangle {
                        radius: Metrics.radiusSm
                        color: breadcrumbLink.hovered ? Colors.secondary : Colors.transparent
                        border.color: Colors.accent
                        border.width: breadcrumbLink.activeFocus ? Metrics.focusRingWidth : Metrics.spacingNone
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
                    Accessible.description: qsTr("CURRENT PAGE")
                    textFormat: Text.PlainText
                }

                Shape {
                    visible: !breadcrumbDelegate.modelData.isLast
                    width: visible ? Metrics.iconSm : 0
                    height: Metrics.iconSm
                    anchors.verticalCenter: parent.verticalCenter
                    transform: Scale {
                        xScale: Metrics.iconSm / 24
                        yScale: Metrics.iconSm / 24
                    }

                    Accessible.ignored: true

                    ShapePath {
                        strokeColor: Colors.mutedForeground
                        strokeWidth: Metrics.iconStroke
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
            width: Metrics.inputHeightCompact
            height: Metrics.inputHeightCompact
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
            leftPadding: Metrics.controlPaddingCompact
            rightPadding: Metrics.spacingXs
            topPadding: Metrics.spacingNone
            bottomPadding: Metrics.spacingNone
            focusPolicy: Qt.StrongFocus

            Accessible.role: Accessible.Button
            Accessible.name: qsTr("SIGN IN")
            Keys.onReturnPressed: function(event) {
                if (!event.isAutoRepeat && signInButton.enabled)
                    signInButton.clicked();
                event.accepted = signInButton.enabled;
            }
            Keys.onEnterPressed: function(event) {
                if (!event.isAutoRepeat && signInButton.enabled)
                    signInButton.clicked();
                event.accepted = signInButton.enabled;
            }

            contentItem: Row {
                id: signInContent

                spacing: Metrics.spacingXs

                Text {
                    anchors.verticalCenter: parent.verticalCenter
                    text: qsTr("SIGN IN")
                    color: Colors.foreground
                    font: Theme.fontBody

                    Accessible.ignored: true
                    textFormat: Text.PlainText
                }

                Rectangle {
                    width: Metrics.chipHeight
                    height: Metrics.chipHeight
                    anchors.verticalCenter: parent.verticalCenter
                    radius: Metrics.radiusFull
                    color: Colors.transparent

                    Text {
                        anchors.centerIn: parent
                        text: "→"
                        color: Colors.foreground
                        font.family: Theme.fontFamilyBody
                        font.pixelSize: Theme.fontSizeBodyLarge

                        Accessible.ignored: true
                        textFormat: Text.PlainText
                    }
                }
            }

            background: Rectangle {
                radius: Metrics.radiusFull
                color: signInButton.hovered || signInButton.activeFocus ? Colors.secondary : Colors.transparent
                border.color: signInButton.activeFocus ? Colors.accent : Colors.secondary
                border.width: signInButton.activeFocus ? Metrics.focusRingWidth : Metrics.borderWidth
            }

            onClicked: App.openAuth()
        }
    }
}
