pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Shapes
import QtQuick.Window

Button {
    id: root

    property var profile: Auth.profile
    property real credits: Billing.totalCredits
    property bool restoreFocusOnClose: false
    property bool compact: App.windowWidth < Metrics.mobileBreakpoint
    readonly property string profileName: valueFromProfile(["display_name", "displayName", "name", "full_name"])
    readonly property string profileEmail: valueFromProfile(["email"])
    readonly property string displayName: root.profileName.length > 0 ? root.profileName : qsTr("USER")
    readonly property string accountDetail: root.profileEmail.length > 0 ? root.profileEmail : qsTr("PERSONAL")
    readonly property string tierText: {
        const tier = String(Auth.tier || "").trim()
        return (tier.length > 0 ? tier : "free").toUpperCase()
    }

    objectName: "accountMenu"
    implicitWidth: Metrics.touchTargetSize
    implicitHeight: root.compact ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
    width: implicitWidth
    height: implicitHeight
    padding: 0
    rightPadding: Metrics.spacingXs
    focusPolicy: Qt.StrongFocus
    hoverEnabled: true

    Accessible.role: Accessible.Button
    Accessible.name: qsTr("ACCOUNT MENU FOR %1").arg(root.displayName)
    Accessible.description: qsTr("OPENS PERSONAL ACCOUNT, CREDITS, USAGE, API KEYS, BILLING, AND SIGN-OUT ACTIONS")
    Accessible.expandable: true
    Accessible.expanded: accountMenuPopup.opened
    Keys.onReturnPressed: function(event) {
        if (!event.isAutoRepeat && root.enabled)
            root.openMenu(false);
        event.accepted = root.enabled;
    }
    Keys.onEnterPressed: function(event) {
        if (!event.isAutoRepeat && root.enabled)
            root.openMenu(false);
        event.accepted = root.enabled;
    }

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

    function openMenu(lastItem) {
        root.restoreFocusOnClose = root.activeFocus;
        accountMenuPopup.open();
        if (lastItem)
            accountMenuPopup.currentIndex = accountMenuPopup.count - 1;
    }

    function openUsage() {
        accountMenuPopup.close();
        App.openUsage();
    }

    function openApiKeys() {
        accountMenuPopup.close();
        App.openAccessKeys();
    }

    function openBilling() {
        accountMenuPopup.close();
        App.openBilling();
    }

    function openCredits() {
        accountMenuPopup.close();
        App.openDialog("add-credits");
    }

    function openPersonalAccount() {
        accountMenuPopup.close();
        App.openAuth();
    }

    function signOut() {
        accountMenuPopup.close();
        App.goHome();
        Auth.logout();
    }

    function iconPath(kind) {
        if (kind === "personal")
            return "M19 21 V19 A4 4 0 0 0 15 15 H9 A4 4 0 0 0 5 19 V21 M16 7 A4 4 0 1 1 8 7 A4 4 0 0 1 16 7";
        if (kind === "usage")
            return "M4 3 H9 A1 1 0 0 1 10 4 V11 A1 1 0 0 1 9 12 H4 A1 1 0 0 1 3 11 V4 A1 1 0 0 1 4 3 M15 3 H20 A1 1 0 0 1 21 4 V7 A1 1 0 0 1 20 8 H15 A1 1 0 0 1 14 7 V4 A1 1 0 0 1 15 3 M15 12 H20 A1 1 0 0 1 21 13 V20 A1 1 0 0 1 20 21 H15 A1 1 0 0 1 14 20 V13 A1 1 0 0 1 15 12 M4 16 H9 A1 1 0 0 1 10 17 V20 A1 1 0 0 1 9 21 H4 A1 1 0 0 1 3 20 V17 A1 1 0 0 1 4 16";
        if (kind === "apiKeys")
            return "M2 21 L11.6 11.4 M7.5 15.5 L9.8 17.8 A1 1 0 0 1 9.8 19.2 L7.7 21.3 A1 1 0 0 1 6.3 21.3 L4 19 M21 7.5 A5.5 5.5 0 1 1 10 7.5 A5.5 5.5 0 0 1 21 7.5";
        if (kind === "billing")
            return "M4 5 H20 A2 2 0 0 1 22 7 V17 A2 2 0 0 1 20 19 H4 A2 2 0 0 1 2 17 V7 A2 2 0 0 1 4 5 M2 10 H22 M6 14 H8";
        if (kind === "signOut")
            return "M16 17 L21 12 L16 7 M21 12 H9 M9 21 H5 A2 2 0 0 1 3 19 V5 A2 2 0 0 1 5 3 H9";
        if (kind === "chevron")
            return "M9 18 L15 12 L9 6";
        return "";
    }

    component ActionIcon: Shape {
        id: actionIcon

        property string kind: ""
        property color iconColor: Colors.foreground
        property real pathScale: 2 / 3

        width: Metrics.iconSm
        height: Metrics.iconSm
        transform: Scale {
            xScale: actionIcon.pathScale
            yScale: actionIcon.pathScale
        }

        Accessible.ignored: true

        ShapePath {
            strokeColor: actionIcon.iconColor
            strokeWidth: Metrics.iconStrokeStrong
            fillColor: Colors.transparent
            capStyle: ShapePath.RoundCap
            joinStyle: ShapePath.RoundJoin

            PathSvg {
                path: root.iconPath(actionIcon.kind)
            }
        }
    }

    component ActionContent: Row {
        property string label: ""
        property string iconName: ""
        property color contentColor: Colors.foreground

        spacing: Metrics.spacingSm

        ActionIcon {
            kind: parent.iconName
            iconColor: parent.contentColor
            anchors.verticalCenter: parent.verticalCenter
        }

        Text {
            width: Math.max(0, parent.width - Metrics.iconSm - Metrics.spacingSm)
            anchors.verticalCenter: parent.verticalCenter
            text: parent.label
            color: parent.contentColor
            font: Theme.fontBody
            elide: Text.ElideRight

            Accessible.ignored: true
            textFormat: Text.PlainText
        }
    }

    contentItem: Row {
        spacing: Metrics.spacingXs

        Avatar {
            id: triggerAvatar

            width: Metrics.avatarSizeTrigger
            height: Metrics.avatarSizeTrigger
            anchors.verticalCenter: parent.verticalCenter
            profile: root.profile
        }

        ActionIcon {
            kind: "chevron"
            iconColor: Colors.mutedForeground
            pathScale: 0.5
            width: Metrics.iconXs
            height: Metrics.iconXs
            anchors.verticalCenter: parent.verticalCenter
        }
    }

    background: Rectangle {
        radius: Metrics.radiusPill
        color: accountMenuPopup.opened || root.hovered || root.activeFocus ? Colors.secondary : Colors.transparent
        border.color: Colors.accent
        border.width: root.activeFocus ? Metrics.borderWidthStrong : Metrics.spacingNone
    }

    onClicked: root.openMenu(false)

    Keys.onDownPressed: function(event) {
        root.openMenu(false);
        event.accepted = true;
    }

    Keys.onUpPressed: function(event) {
        root.openMenu(true);
        event.accepted = true;
    }

    Keys.onEscapePressed: function(event) {
        if (accountMenuPopup.opened) {
            accountMenuPopup.close();
            event.accepted = true;
        }
    }

    Menu {
        id: accountMenuPopup

        parent: root
        readonly property real windowWidth: root.Window.window ? root.Window.window.width : Number.MAX_SAFE_INTEGER
        readonly property real windowHeight: root.Window.window ? root.Window.window.height : Number.MAX_SAFE_INTEGER
        readonly property real globalTop: root.mapToItem(null, 0, 0).y
        x: Math.max(Metrics.spacingSm - root.mapToItem(null, 0, 0).x, root.width - width)
        y: Math.min(root.height + Metrics.spacingXs, Math.max(Metrics.spacingSm, windowHeight - globalTop - height - Metrics.spacingSm))
        width: Metrics.menuWidth
        padding: Metrics.spacingXs
        focus: true
        modal: false
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside

        onClosed: {
            if (root.restoreFocusOnClose && root.visible && root.enabled)
                root.forceActiveFocus(Qt.OtherFocusReason);
            root.restoreFocusOnClose = false;
        }

        background: Rectangle {
            color: Colors.popover
            radius: Metrics.radiusBase
            border.color: Colors.border
            border.width: Metrics.borderWidth
        }

        MenuItem {
            id: profileLabel

            objectName: "accountProfile"
            enabled: false
            implicitHeight: Metrics.menuItemHeight
            padding: Metrics.spacingSm
            background: null

            Accessible.name: qsTr("%1, %2").arg(root.displayName).arg(root.accountDetail)

            contentItem: RowLayout {
                spacing: Metrics.spacingSm

                Avatar {
                    Layout.preferredWidth: Metrics.avatarSizeMd
                    Layout.preferredHeight: Metrics.avatarSizeMd
                    profile: root.profile
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: Metrics.spacing2xs

                    Text {
                        Layout.fillWidth: true
                        text: root.displayName
                        color: Colors.foreground
                        font.family: Theme.fontFamilyBody
                        font.pixelSize: Theme.fontSizeBody
                        font.weight: Theme.fontWeightMedium
                        elide: Text.ElideRight

                        Accessible.ignored: true
                        textFormat: Text.PlainText
                    }

                    Text {
                        Layout.fillWidth: true
                        text: root.accountDetail
                        color: Colors.mutedForeground
                        font: Theme.fontSmall
                        elide: Text.ElideRight

                        Accessible.ignored: true
                        textFormat: Text.PlainText
                    }
                }

                Badge {
                    Layout.alignment: Qt.AlignTop
                    text: root.tierText
                    variant: "secondary"
                    maxWidth: Metrics.contentWidthNarrow / 4
                }
            }
        }

        MenuSeparator {
            padding: 0
            implicitHeight: Metrics.spacingXs + Metrics.borderWidth
            contentItem: Rectangle {
                implicitHeight: Metrics.dividerHeight
                color: Colors.border
            }
        }

        MenuItem {
            id: personalItem

            objectName: "personalAccountMenuItem"
            text: qsTr("PERSONAL")
            implicitHeight: root.compact ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
            leftPadding: Metrics.spacingSm
            rightPadding: Metrics.spacingSm
            topPadding: Metrics.spacingXs
            bottomPadding: Metrics.spacingXs

            Accessible.name: text
            Accessible.role: Accessible.MenuItem
            Accessible.description: qsTr("OPEN THE PERSONAL ACCOUNT HOME")

            contentItem: ActionContent {
                label: personalItem.text
                iconName: "personal"
            }

            background: Rectangle {
                radius: Metrics.radiusSm
                color: personalItem.highlighted || personalItem.hovered ? Colors.secondary : Colors.transparent
            }

            onTriggered: root.openPersonalAccount()
        }

        MenuSeparator {
            padding: 0
            implicitHeight: Metrics.spacingXs + Metrics.borderWidth
            contentItem: Rectangle {
                implicitHeight: Metrics.dividerHeight
                color: Colors.border
            }
        }

        MenuItem {
            id: creditsLabel

            objectName: "accountCredits"
            implicitHeight: root.compact ? Metrics.minimumTouchTarget : Metrics.chipHeight + Metrics.spacingSm
            padding: Metrics.spacingSm

            Accessible.role: Accessible.MenuItem
            Accessible.name: qsTr("CREDITS BALANCE: %1. ACTIVATE TO TOP UP.").arg(menuCredits.Accessible.name)
            Accessible.description: qsTr("OPENS THE CREDIT TOP-UP FLOW")

            contentItem: CreditBalance {
                id: menuCredits

                objectName: "menuCreditBalance"
                credits: root.credits
                showLabel: true
                maxWidth: accountMenuPopup.width - 2 * Metrics.spacingXs - 2 * creditsLabel.padding
            }

            background: Rectangle {
                radius: Metrics.radiusSm
                color: creditsLabel.highlighted || creditsLabel.hovered ? Colors.secondary : Colors.transparent
            }

            onTriggered: root.openCredits()
        }

        MenuSeparator {
            padding: 0
            implicitHeight: Metrics.spacingXs + Metrics.borderWidth
            contentItem: Rectangle {
                implicitHeight: Metrics.dividerHeight
                color: Colors.border
            }
        }

        MenuItem {
            id: usageItem

            objectName: "usageMenuItem"
            text: qsTr("USAGE")
            implicitHeight: root.compact ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
            leftPadding: Metrics.spacingSm
            rightPadding: Metrics.spacingSm
            topPadding: Metrics.spacingXs
            bottomPadding: Metrics.spacingXs

            Accessible.role: Accessible.MenuItem
            Accessible.name: text

            contentItem: ActionContent {
                label: usageItem.text
                iconName: "usage"
            }

            background: Rectangle {
                radius: Metrics.radiusSm
                color: usageItem.highlighted || usageItem.hovered ? Colors.secondary : Colors.transparent
            }

            onTriggered: root.openUsage()
        }

        MenuItem {
            id: apiKeysItem

            objectName: "apiKeysMenuItem"
            text: qsTr("API KEYS")
            implicitHeight: root.compact ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
            leftPadding: Metrics.spacingSm
            rightPadding: Metrics.spacingSm
            topPadding: Metrics.spacingXs
            bottomPadding: Metrics.spacingXs

            Accessible.role: Accessible.MenuItem
            Accessible.name: text

            contentItem: ActionContent {
                label: apiKeysItem.text
                iconName: "apiKeys"
            }

            background: Rectangle {
                radius: Metrics.radiusSm
                color: apiKeysItem.highlighted || apiKeysItem.hovered ? Colors.secondary : Colors.transparent
            }

            onTriggered: root.openApiKeys()
        }

        MenuItem {
            id: billingItem

            objectName: "billingMenuItem"
            text: qsTr("BILLING")
            implicitHeight: root.compact ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
            leftPadding: Metrics.spacingSm
            rightPadding: Metrics.spacingSm
            topPadding: Metrics.spacingXs
            bottomPadding: Metrics.spacingXs

            Accessible.role: Accessible.MenuItem
            Accessible.name: text

            contentItem: ActionContent {
                label: billingItem.text
                iconName: "billing"
            }

            background: Rectangle {
                radius: Metrics.radiusSm
                color: billingItem.highlighted || billingItem.hovered ? Colors.secondary : Colors.transparent
            }

            onTriggered: root.openBilling()
        }

        MenuSeparator {
            padding: 0
            implicitHeight: Metrics.spacingXs + Metrics.borderWidth
            contentItem: Rectangle {
                implicitHeight: Metrics.dividerHeight
                color: Colors.border
            }
        }

        MenuItem {
            id: signOutItem

            objectName: "signOutMenuItem"
            text: qsTr("SIGN OUT")
            implicitHeight: root.compact ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
            leftPadding: Metrics.spacingSm
            rightPadding: Metrics.spacingSm
            topPadding: Metrics.spacingXs
            bottomPadding: Metrics.spacingXs

            Accessible.role: Accessible.MenuItem
            Accessible.name: text

            contentItem: ActionContent {
                label: signOutItem.text
                iconName: "signOut"
                contentColor: Colors.destructive
            }

            background: Rectangle {
                radius: Metrics.radiusSm
                color: signOutItem.highlighted || signOutItem.hovered ? Colors.secondary : Colors.transparent
            }

            onTriggered: root.signOut()
        }
    }
}
