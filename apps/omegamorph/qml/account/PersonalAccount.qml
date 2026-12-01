import OmegaMorph
import QtQuick
import QtQuick.Layouts

Item {
    id: root

    property string accountName: Auth.displayName
    property string email: Auth.email
    property string userId: Auth.userId
    property string tier: Auth.tier
    property string plan: Auth.plan
    property double creditBalance: Auth.creditBalance
    property double bonusBalance: Auth.bonusBalance
    property double totalBalance: Auth.totalBalance
    property bool sessionStored: Auth.hasStoredSession
    property bool sessionBusy: Auth.busy
    property bool sessionReady: Auth.ready
    property string pendingAction: ""
    property string errorMessage: ""
    property string successMessage: ""
    property string noticeMessage: ""
    property string noticeKind: "info"
    readonly property bool compact: width < Metrics.breakpointSm
    readonly property string resolvedName: {
        const name = root.accountName.trim()
        if (name.length > 0)
            return name
        const email = root.email.trim()
        return email.length > 0 ? email.split("@")[0] : qsTr("User")
    }

    signal refreshRequested()
    signal logoutRequested()
    signal logoutAllRequested()

    function formattedCredits(value) {
        const number = Number(value)
        if (!isFinite(number))
            return "0"
        const decimals = Math.abs(number - Math.round(number)) > 0.0001 ? 2 : 0
        return number.toLocaleString(Qt.locale(), "f", decimals)
    }

    objectName: "personalAccount"
    implicitWidth: Metrics.contentWidth
    implicitHeight: layout.implicitHeight

    ColumnLayout {
        id: layout

        anchors.left: parent.left
        anchors.right: parent.right
        spacing: Metrics.spacingXl

        SectionHeader {
            Layout.fillWidth: true
            title: qsTr("Personal account")
            description: qsTr("Your identity, balances, and native session controls.")
        }

        AuthStatus {
            Layout.fillWidth: true
            kind: "error"
            message: root.errorMessage
        }

        AuthStatus {
            Layout.fillWidth: true
            kind: "success"
            message: root.successMessage
        }

        AuthStatus {
            Layout.fillWidth: true
            kind: root.noticeKind
            message: root.noticeMessage
        }

        Card {
            Layout.fillWidth: true
            contentPadding: root.compact ? Metrics.cardPaddingCompact : Metrics.cardPadding
            implicitHeight: profileLayout.implicitHeight + contentPadding * 2

            ColumnLayout {
                id: profileLayout

                anchors.left: parent.left
                anchors.right: parent.right
                spacing: Metrics.spacingLg

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Metrics.spacingLg

                    Avatar {
                        Layout.preferredWidth: Metrics.spacing4xl
                        Layout.preferredHeight: Metrics.spacing4xl
                        profile: null
                        name: root.resolvedName
                        email: root.email
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: Metrics.spacing2xs

                        Text {
                            Layout.fillWidth: true
                            text: root.resolvedName
                            color: Colors.foreground
                            font: Theme.fontHeadline
                            elide: Text.ElideRight
                            textFormat: Text.PlainText
                            Accessible.role: Accessible.Heading
                            Accessible.name: root.resolvedName
                        }

                        Text {
                            Layout.fillWidth: true
                            visible: root.email.trim().length > 0
                            text: root.email
                            color: Colors.mutedForeground
                            font: Theme.fontBody
                            elide: Text.ElideMiddle
                            textFormat: Text.PlainText
                            Accessible.role: Accessible.StaticText
                            Accessible.name: qsTr("Email address: %1").arg(root.email)
                        }
                    }

                    Badge {
                        Layout.alignment: Qt.AlignTop
                        text: root.tier.trim().length > 0 ? root.tier.toUpperCase() : qsTr("FREE")
                        variant: "secondary"
                        maxWidth: Metrics.contentWidthNarrow / 2
                    }
                }
            }
        }

        Card {
            Layout.fillWidth: true
            contentPadding: root.compact ? Metrics.cardPaddingCompact : Metrics.cardPadding
            implicitHeight: detailsLayout.implicitHeight + contentPadding * 2

            ColumnLayout {
                id: detailsLayout

                anchors.left: parent.left
                anchors.right: parent.right
                spacing: Metrics.spacingLg

                SectionHeader {
                    Layout.fillWidth: true
                    title: qsTr("Account details")
                    description: qsTr("Read-only details reported by the authentication service.")
                }

                GridLayout {
                    Layout.fillWidth: true
                    columns: root.compact ? 1 : 2
                    columnSpacing: Metrics.spacingXl
                    rowSpacing: Metrics.spacingLg

                    AccountDetail {
                        Layout.fillWidth: true
                        label: qsTr("Display name")
                        value: root.resolvedName
                    }

                    AccountDetail {
                        Layout.fillWidth: true
                        label: qsTr("Email address")
                        value: root.email
                    }

                    AccountDetail {
                        Layout.fillWidth: true
                        label: qsTr("Account ID")
                        value: root.userId
                    }

                    AccountDetail {
                        Layout.fillWidth: true
                        label: qsTr("Plan")
                        value: root.plan
                    }

                    AccountDetail {
                        Layout.fillWidth: true
                        label: qsTr("Available credits")
                        value: root.formattedCredits(root.totalBalance)
                    }

                    AccountDetail {
                        Layout.fillWidth: true
                        label: qsTr("Credit balance")
                        value: root.formattedCredits(root.creditBalance)
                    }

                    AccountDetail {
                        Layout.fillWidth: true
                        label: qsTr("Bonus credits")
                        value: root.formattedCredits(root.bonusBalance)
                    }

                    AccountDetail {
                        Layout.fillWidth: true
                        label: qsTr("Tier")
                        value: root.tier
                    }
                }
            }
        }

        Card {
            Layout.fillWidth: true
            contentPadding: root.compact ? Metrics.cardPaddingCompact : Metrics.cardPadding
            implicitHeight: sessionLayout.implicitHeight + contentPadding * 2

            ColumnLayout {
                id: sessionLayout

                anchors.left: parent.left
                anchors.right: parent.right
                spacing: Metrics.spacingLg

                SectionHeader {
                    Layout.fillWidth: true
                    title: qsTr("Session")
                    description: qsTr("OmegaMorph renews short-lived sessions natively and keeps saved credentials out of the interface.")
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Metrics.spacingMd

                    Badge {
                        text: root.sessionReady ? qsTr("Signed in") : qsTr("Restoring")
                        variant: "secondary"
                    }

                    Text {
                        Layout.fillWidth: true
                        text: root.sessionStored
                              ? qsTr("A saved session is available for native restore on this device.")
                              : qsTr("This active session is not saved for restore after restarting.")
                        color: Colors.mutedForeground
                        font: Theme.fontSmall
                        wrapMode: Text.WordWrap
                        textFormat: Text.PlainText
                    }
                }

                BusyIndicator {
                    Layout.fillWidth: true
                    visible: root.sessionBusy && root.pendingAction.length === 0
                    running: visible
                    size: Metrics.iconMd
                    text: qsTr("Renewing the session securely")
                }

                SecondaryButton {
                    Layout.fillWidth: true
                    Layout.preferredHeight: Metrics.minimumTouchTarget
                    text: root.pendingAction === "refresh" || root.sessionBusy ? qsTr("Refreshing session") : qsTr("Refresh session")
                    busy: root.pendingAction === "refresh" || (root.pendingAction.length === 0 && root.sessionBusy)
                    enabled: root.pendingAction.length === 0 && !root.sessionBusy && root.sessionReady
                    accessibleName: qsTr("Refresh the native session")
                    onClicked: root.refreshRequested()
                }
            }
        }

        Card {
            Layout.fillWidth: true
            contentPadding: root.compact ? Metrics.cardPaddingCompact : Metrics.cardPadding
            implicitHeight: signOutLayout.implicitHeight + contentPadding * 2

            ColumnLayout {
                id: signOutLayout

                anchors.left: parent.left
                anchors.right: parent.right
                spacing: Metrics.spacingLg

                SectionHeader {
                    Layout.fillWidth: true
                    title: qsTr("Sign-in options")
                    description: qsTr("Sign out only this device, or end every session associated with this account.")
                }

                GridLayout {
                    Layout.fillWidth: true
                    columns: root.compact ? 1 : 2
                    columnSpacing: Metrics.spacingMd
                    rowSpacing: Metrics.spacingMd

                    SecondaryButton {
                        Layout.fillWidth: true
                        Layout.preferredHeight: Metrics.minimumTouchTarget
                        text: root.pendingAction === "logout" ? qsTr("Signing out") : qsTr("Sign out")
                        busy: root.pendingAction === "logout"
                        enabled: root.pendingAction.length === 0
                        accessibleName: qsTr("Sign out on this device")
                        onClicked: root.logoutRequested()
                    }

                    PrimaryButton {
                        Layout.fillWidth: true
                        Layout.preferredHeight: Metrics.minimumTouchTarget
                        text: root.pendingAction === "logout-all" ? qsTr("Signing out everywhere") : qsTr("Sign out on all devices")
                        busy: root.pendingAction === "logout-all"
                        enabled: root.pendingAction.length === 0 && root.sessionReady
                        normalBackground: Colors.destructiveMuted
                        hoveredBackground: Colors.destructiveMuted
                        pressedBackground: Colors.destructiveMuted
                        foregroundColor: Colors.destructive
                        hoveredForegroundColor: Colors.destructive
                        selectionBorder: false
                        accessibleName: qsTr("Sign out on all devices")
                        onClicked: logoutAllDialog.open()
                    }
                }
            }
        }
    }

    ConfirmDialog {
        id: logoutAllDialog

        title: qsTr("Sign out on all devices?")
        message: qsTr("This ends every active session for your account, including this one. You will need your password to sign in again.")
        confirmText: qsTr("Sign out everywhere")
        cancelText: qsTr("Keep sessions")
        destructive: true
        busy: root.pendingAction === "logout-all"
        onConfirmed: root.logoutAllRequested()
    }
}
