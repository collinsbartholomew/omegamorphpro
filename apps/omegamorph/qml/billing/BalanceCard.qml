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
            return qsTr("%1 min").arg(total)
        const hours = Math.floor(total / 60)
        const minutes = total % 60
        return minutes > 0 ? qsTr("%1h %2m").arg(hours).arg(minutes) : qsTr("%1h").arg(hours)
    }

    readonly property string remainingText: root.remainingMinutes >= 1
            ? qsTr("About %1 of generation remaining").arg(root.formatDuration(root.remainingMinutes)) : ""

    objectName: "billingBalanceCard"
    contentPadding: Metrics.cardPadding
    implicitHeight: layout.implicitHeight + 2 * contentPadding
    Accessible.name: qsTr("Credit balance")
    Accessible.description: root.billing.balanceLoaded
            ? qsTr("%1 total credits available").arg(formatCredits(root.billing.totalCredits))
            : qsTr("Credit balance has not loaded")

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
                    text: qsTr("Available balance")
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
                    text: qsTr("credits")
                    color: Colors.mutedForeground
                    font: Theme.fontBody
                    textFormat: Text.PlainText
                    Accessible.ignored: true
                }

                Text {
                    objectName: "billingOutOfCreditsNudge"

                    Layout.fillWidth: true
                    visible: root.billing.balanceLoaded && Number(root.billing.totalCredits) <= 0
                    text: qsTr("You're out of credits — top up to keep morphing.")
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
                Accessible.name: qsTr("Refreshing credit balance")
                Layout.alignment: Qt.AlignTop
            }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: Metrics.spacingXl

            ColumnLayout {
                spacing: Metrics.spacing2xs

                Text {
                    text: qsTr("Purchased")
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
                    Accessible.name: qsTr("%1 purchased credits").arg(text)
                }
            }

            ColumnLayout {
                spacing: Metrics.spacing2xs

                Text {
                    text: qsTr("Bonus")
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
                    Accessible.name: qsTr("%1 bonus credits").arg(text)
                }
            }

            Item {
                Layout.fillWidth: true
            }

            Badge {
                visible: root.billing.plan.length > 0
                text: root.billing.plan
                variant: "outline"
                Accessible.name: qsTr("Current plan: %1").arg(root.billing.plan)
            }
        }

        ErrorState {
            Layout.fillWidth: true
            visible: root.billing.balanceError.length > 0
            framed: false
            title: qsTr("Balance unavailable")
            message: root.billing.balanceError
            retryBusy: root.billing.balanceLoading
            onRetry: root.billing.refreshBalance()
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: Metrics.spacingSm

            PrimaryButton {
                objectName: "billingAddCreditsButton"
                text: qsTr("Add credits")
                enabled: !root.billing.paymentPending
                accessibleDescription: root.billing.paymentPending
                        ? qsTr("Finish or cancel the pending payment before creating another order")
                        : qsTr("Choose a credit package")
                onClicked: root.addCreditsRequested()
            }

            SecondaryButton {
                objectName: "billingRefreshBalanceButton"
                text: qsTr("Refresh")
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
            text: qsTr("A payment is already in progress. Its status and verification controls are shown below.")
            color: Colors.mutedForeground
            font: Theme.fontSmall
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            Accessible.ignored: true
        }
    }
}
