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
    property var appController: App
    readonly property bool windowCompact: App.windowWidth < Metrics.mobileBreakpoint
    readonly property string resolvedName: {
        const name = root.accountName.trim()
        if (name.length > 0)
            return name
        const email = root.email.trim()
        return email.length > 0 ? email.split("@")[0] : qsTr("USER")
    }

    signal refreshRequested()
    signal logoutRequested()

    function requestLogoutAll() {
        appController.openDialog("logout-all", {
            title: qsTr("SIGN OUT ON ALL DEVICES?"),
            message: qsTr("THIS ENDS EVERY ACTIVE SESSION FOR YOUR ACCOUNT, INCLUDING THIS ONE. YOU WILL NEED YOUR PASSWORD TO SIGN IN AGAIN."),
            confirmText: qsTr("SIGN OUT EVERYWHERE"),
            cancelText: qsTr("KEEP SESSIONS"),
            destructive: true
        })
    }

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
            title: qsTr("PERSONAL ACCOUNT")
            description: qsTr("YOUR IDENTITY, BALANCES, AND NATIVE SESSION CONTROLS.")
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
            contentPadding: root.windowCompact ? Metrics.cardPaddingCompact : Metrics.cardPadding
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
                            Accessible.name: qsTr("EMAIL ADDRESS: %1").arg(root.email)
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
            contentPadding: root.windowCompact ? Metrics.cardPaddingCompact : Metrics.cardPadding
            implicitHeight: detailsLayout.implicitHeight + contentPadding * 2

            ColumnLayout {
                id: detailsLayout

                anchors.left: parent.left
                anchors.right: parent.right
                spacing: Metrics.spacingLg

                SectionHeader {
                    Layout.fillWidth: true
                    title: qsTr("ACCOUNT DETAILS")
                    description: qsTr("READ-ONLY DETAILS REPORTED BY THE AUTHENTICATION SERVICE.")
                }

                GridLayout {
                    Layout.fillWidth: true
                    columns: root.windowCompact ? 1 : 2
                    columnSpacing: Metrics.spacingXl
                    rowSpacing: Metrics.spacingLg

                    AccountDetail {
                        Layout.fillWidth: true
                        label: qsTr("DISPLAY NAME")
                        value: root.resolvedName
                    }

                    AccountDetail {
                        Layout.fillWidth: true
                        label: qsTr("EMAIL ADDRESS")
                        value: root.email
                    }

                    AccountDetail {
                        Layout.fillWidth: true
                        label: qsTr("ACCOUNT ID")
                        value: root.userId
                    }

                    AccountDetail {
                        Layout.fillWidth: true
                        label: qsTr("PLAN")
                        value: root.plan
                    }

                    AccountDetail {
                        Layout.fillWidth: true
                        label: qsTr("AVAILABLE CREDITS")
                        value: root.formattedCredits(root.totalBalance)
                    }

                    AccountDetail {
                        Layout.fillWidth: true
                        label: qsTr("CREDIT BALANCE")
                        value: root.formattedCredits(root.creditBalance)
                    }

                    AccountDetail {
                        Layout.fillWidth: true
                        label: qsTr("BONUS CREDITS")
                        value: root.formattedCredits(root.bonusBalance)
                    }

                    AccountDetail {
                        Layout.fillWidth: true
                        label: qsTr("TIER")
                        value: root.tier
                    }
                }
            }
        }

        Card {
            Layout.fillWidth: true
            contentPadding: root.windowCompact ? Metrics.cardPaddingCompact : Metrics.cardPadding
            implicitHeight: sessionLayout.implicitHeight + contentPadding * 2

            ColumnLayout {
                id: sessionLayout

                anchors.left: parent.left
                anchors.right: parent.right
                spacing: Metrics.spacingLg

                SectionHeader {
                    Layout.fillWidth: true
                    title: qsTr("SESSION")
                    description: qsTr("OMEGAMORPH RENEWS SHORT-LIVED SESSIONS NATIVELY AND KEEPS SAVED CREDENTIALS OUT OF THE INTERFACE.")
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Metrics.spacingMd

                    Badge {
                        text: root.sessionReady ? qsTr("SIGNED IN") : qsTr("RESTORING")
                        variant: "secondary"
                    }

                    Text {
                        Layout.fillWidth: true
                        text: root.sessionStored
                              ? qsTr("A SAVED SESSION IS AVAILABLE FOR NATIVE RESTORE ON THIS DEVICE.")
                              : qsTr("THIS ACTIVE SESSION IS NOT SAVED FOR RESTORE AFTER RESTARTING.")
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
                    text: qsTr("RENEWING THE SESSION SECURELY")
                }

                SecondaryButton {
                    Layout.fillWidth: true
                    Layout.preferredHeight: Metrics.minimumTouchTarget
                    text: root.pendingAction === "refresh" || root.sessionBusy ? qsTr("REFRESHING SESSION") : qsTr("REFRESH SESSION")
                    busy: root.pendingAction === "refresh" || (root.pendingAction.length === 0 && root.sessionBusy)
                    enabled: root.pendingAction.length === 0 && !root.sessionBusy && root.sessionReady
                    accessibleName: qsTr("REFRESH THE NATIVE SESSION")
                    onClicked: root.refreshRequested()
                }
            }
        }

        Card {
            Layout.fillWidth: true
            contentPadding: root.windowCompact ? Metrics.cardPaddingCompact : Metrics.cardPadding
            implicitHeight: signOutLayout.implicitHeight + contentPadding * 2

            ColumnLayout {
                id: signOutLayout

                anchors.left: parent.left
                anchors.right: parent.right
                spacing: Metrics.spacingLg

                SectionHeader {
                    Layout.fillWidth: true
                    title: qsTr("SIGN-IN OPTIONS")
                    description: qsTr("SIGN OUT ONLY THIS DEVICE, OR END EVERY SESSION ASSOCIATED WITH THIS ACCOUNT.")
                }

                GridLayout {
                    Layout.fillWidth: true
                    columns: root.windowCompact ? 1 : 2
                    columnSpacing: Metrics.spacingMd
                    rowSpacing: Metrics.spacingMd

                    SecondaryButton {
                        Layout.fillWidth: true
                        Layout.preferredHeight: Metrics.minimumTouchTarget
                        text: root.pendingAction === "logout" ? qsTr("SIGNING OUT") : qsTr("SIGN OUT")
                        busy: root.pendingAction === "logout"
                        enabled: root.pendingAction.length === 0
                        accessibleName: qsTr("SIGN OUT ON THIS DEVICE")
                        onClicked: root.logoutRequested()
                    }

                    PrimaryButton {
                        Layout.fillWidth: true
                        Layout.preferredHeight: Metrics.minimumTouchTarget
                        text: root.pendingAction === "logout-all" ? qsTr("SIGNING OUT EVERYWHERE") : qsTr("SIGN OUT ON ALL DEVICES")
                        busy: root.pendingAction === "logout-all"
                        enabled: root.pendingAction.length === 0 && root.sessionReady
                        normalBackground: Colors.destructiveMuted
                        hoveredBackground: Colors.destructiveMuted
                        pressedBackground: Colors.destructiveMuted
                        foregroundColor: Colors.destructive
                        hoveredForegroundColor: Colors.destructive
                        selectionBorder: false
                        accessibleName: qsTr("SIGN OUT ON ALL DEVICES")
                        onClicked: root.requestLogoutAll()
                    }
                }
            }
        }
    }
}
