pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Layouts

Card {
    id: root

    property var billing: Billing
    signal addCreditsRequested()

    property int lowCreditThreshold: root.billing.lowCreditThreshold
    property int criticalCreditThreshold: root.billing.criticalCreditThreshold
    readonly property color totalCreditsColor: Number(root.billing.totalCredits) <= root.criticalCreditThreshold
            ? Colors.statusError
            : Number(root.billing.totalCredits) < root.lowCreditThreshold ? Colors.statusWarning
            : Colors.foreground

    // Bootstrap billing rates are the only source for a remaining-time
    // estimate. Without a published rate the line is omitted rather than
    // guessed at.
    readonly property double serverCreditsPerSecond: {
        const value = Number(App.billingCreditsPerSecond)
        return isFinite(value) && value > 0 ? value : 0
    }
    readonly property double remainingMinutes: root.serverCreditsPerSecond > 0
            ? Number(root.billing.totalCredits) / root.serverCreditsPerSecond / 60 : -1

    function formatCredits(value) {
        const numeric = Number(value)
        if (!isFinite(numeric))
            return "0"
        const rounded = Math.round(numeric * 100) / 100
        return rounded.toLocaleString(Qt.locale(), "f", Math.abs(rounded % 1) > 0 ? 2 : 0)
    }

    function formatDuration(totalMinutes) {
        const total = Math.floor(Number(totalMinutes))
        if (!isFinite(total) || total < 0)
            return ""
        if (total < 60)
            return qsTr("%1 MIN").arg(total)
        const hours = Math.floor(total / 60)
        const minutes = total % 60
        return minutes > 0 ? qsTr("%1H %2M").arg(hours).arg(minutes) : qsTr("%1H").arg(hours)
    }

    readonly property string remainingText: root.remainingMinutes >= 1
            ? qsTr("ABOUT %1 OF GENERATION REMAINING").arg(root.formatDuration(root.remainingMinutes)) : ""

    objectName: "billingBalanceCard"
    contentPadding: Metrics.cardPadding
    implicitHeight: layout.implicitHeight + 2 * contentPadding
    Accessible.name: qsTr("CREDIT BALANCE")
    Accessible.description: root.billing.balanceLoaded
            ? qsTr("%1 TOTAL CREDITS AVAILABLE").arg(formatCredits(root.billing.totalCredits))
            : qsTr("CREDIT BALANCE HAS NOT LOADED")

    ColumnLayout {
        id: layout

        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        spacing: Metrics.spacingLg

        RowLayout {
            Layout.fillWidth: true
            spacing: Metrics.spacingMd

            ColumnLayout {
                Layout.fillWidth: true
                spacing: Metrics.spacing2xs

                Text {
                    text: qsTr("AVAILABLE BALANCE")
                    color: Colors.mutedForeground
                    font: Theme.fontLabel
                    textFormat: Text.PlainText
                    Accessible.ignored: true
                }

                Text {
                    objectName: "billingTotalValue"

                    Layout.fillWidth: true
                    text: root.billing.balanceLoaded ? root.formatCredits(root.billing.totalCredits) : "—"
                    color: root.totalCreditsColor
                    font: Theme.fontDisplay
                    elide: Text.ElideRight
                    textFormat: Text.PlainText
                    Accessible.ignored: true
                }

                Text {
                    Layout.fillWidth: true
                    text: qsTr("CREDITS")
                    color: Colors.mutedForeground
                    font: Theme.fontBody
                    textFormat: Text.PlainText
                    Accessible.ignored: true
                }

                Text {
                    objectName: "billingOutOfCreditsNudge"

                    Layout.fillWidth: true
                    visible: root.billing.balanceLoaded && Number(root.billing.totalCredits) <= 0
                    text: qsTr("YOU'RE OUT OF CREDITS — TOP UP TO KEEP MORPHING.")
                    color: Colors.statusWarning
                    font: Theme.fontSmall
                    wrapMode: Text.WordWrap
                    textFormat: Text.PlainText
                    Accessible.ignored: true
                }

                Text {
                    Layout.fillWidth: true
                    visible: root.remainingText.length > 0
                    text: root.remainingText
                    color: Colors.textSecondary
                    font: Theme.fontSmall
                    wrapMode: Text.WordWrap
                    textFormat: Text.PlainText
                    Accessible.ignored: true
                }
            }

            BusyIndicator {
                visible: root.billing.balanceLoading
                running: visible
                size: Metrics.iconLg
                strokeWidth: Metrics.borderWidthStrong
                Accessible.name: qsTr("REFRESHING CREDIT BALANCE")
                Layout.alignment: Qt.AlignTop
            }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: Metrics.spacingXl

            ColumnLayout {
                spacing: Metrics.spacing2xs

                Text {
                    text: qsTr("PURCHASED")
                    color: Colors.mutedForeground
                    font: Theme.fontSmall
                    textFormat: Text.PlainText
                    Accessible.ignored: true
                }

                Text {
                    text: root.formatCredits(root.billing.creditBalance)
                    color: Colors.foreground
                    font: Theme.fontStrong
                    textFormat: Text.PlainText
                    Accessible.name: qsTr("%1 PURCHASED CREDITS").arg(text)
                }
            }

            ColumnLayout {
                spacing: Metrics.spacing2xs

                Text {
                    text: qsTr("BONUS")
                    color: Colors.mutedForeground
                    font: Theme.fontSmall
                    textFormat: Text.PlainText
                    Accessible.ignored: true
                }

                Text {
                    text: root.formatCredits(root.billing.bonusBalance)
                    color: Colors.foreground
                    font: Theme.fontStrong
                    textFormat: Text.PlainText
                    Accessible.name: qsTr("%1 BONUS CREDITS").arg(text)
                }
            }

            Item {
                Layout.fillWidth: true
            }

            Badge {
                visible: root.billing.plan.length > 0
                text: root.billing.plan
                variant: "outline"
                Accessible.name: qsTr("CURRENT PLAN: %1").arg(root.billing.plan)
            }
        }

        ErrorState {
            Layout.fillWidth: true
            visible: root.billing.balanceError.length > 0
            framed: false
            title: qsTr("BALANCE UNAVAILABLE")
            message: root.billing.balanceError
            retryBusy: root.billing.balanceLoading
            onRetry: root.billing.refreshBalance()
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: Metrics.spacingSm

            PrimaryButton {
                objectName: "billingAddCreditsButton"
                text: qsTr("ADD CREDITS")
                enabled: !root.billing.paymentPending
                accessibleDescription: root.billing.paymentPending
                        ? qsTr("FINISH OR CANCEL THE PENDING PAYMENT BEFORE CREATING ANOTHER ORDER")
                        : qsTr("CHOOSE A CREDIT PACKAGE")
                onClicked: root.addCreditsRequested()
            }

            SecondaryButton {
                objectName: "billingRefreshBalanceButton"
                text: qsTr("REFRESH")
                busy: root.billing.balanceLoading
                onClicked: root.billing.refreshBalance()
            }

            Item {
                Layout.fillWidth: true
            }
        }

        Text {
            Layout.fillWidth: true
            visible: root.billing.paymentPending
            text: qsTr("A PAYMENT IS ALREADY IN PROGRESS. ITS STATUS AND VERIFICATION CONTROLS ARE SHOWN BELOW.")
            color: Colors.mutedForeground
            font: Theme.fontSmall
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            Accessible.ignored: true
        }
    }
}
