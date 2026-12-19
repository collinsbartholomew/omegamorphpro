pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Layouts

Card {
    id: root

    property var billing: Billing
    readonly property bool compact: width < Metrics.mobileBreakpoint

    function formatCredits(value, signed) {
        const numeric = Number(value)
        if (!isFinite(numeric))
            return "0"
        const rounded = Math.round(numeric * 100) / 100
        const formatted = Math.abs(rounded).toLocaleString(Qt.locale(), "f", Math.abs(rounded % 1) > 0 ? 2 : 0)
        if (signed)
            return (rounded > 0 ? "+" : rounded < 0 ? "−" : "") + formatted
        return formatted
    }

    function formatDate(value) {
        if (value === undefined || value === null || String(value).length === 0)
            return qsTr("DATE UNAVAILABLE")
        const parsed = new Date(value)
        if (isNaN(parsed.getTime()))
            return String(value)
        return Qt.formatDateTime(parsed, "MMM d, yyyy 'at' h:mm AP")
    }

    function kindLabel(kind) {
        const normalized = String(kind || "manual").toLowerCase()
        switch (normalized) {
        case "purchase": return qsTr("CREDIT PURCHASE")
        case "generation":
        case "usage":
        case "burn": return qsTr("CREDIT USAGE")
        case "refund": return qsTr("CREDIT REFUND")
        case "signup_bonus": return qsTr("SIGN-UP BONUS")
        case "credit_key":
        case "access_key": return qsTr("CREDIT ACTIVATION")
        case "adjustment":
        case "manual": return qsTr("BALANCE ADJUSTMENT")
        case "referral": return qsTr("REFERRAL CREDIT")
        default:
            return normalized.replace(/[_-]+/g, " ").replace(/^./, function(character) {
                return character.toUpperCase()
            })
        }
    }

    function entryTitle(entry) {
        const note = String(entry.note || "").trim()
        return note.length > 0 ? note : kindLabel(entry.kind || entry.type)
    }

    function hasBalanceAfter(entry) {
        return entry.balance_after !== undefined && entry.balance_after !== null && isFinite(Number(entry.balance_after))
    }

    objectName: "billingTransactionHistory"
    contentPadding: Metrics.cardPadding
    implicitHeight: layout.implicitHeight + 2 * contentPadding
    Accessible.name: qsTr("TRANSACTION HISTORY")
    Accessible.description: qsTr("CREDIT LEDGER ENTRIES RETURNED BY THE BILLING SERVICE")

    ColumnLayout {
        id: layout

        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        spacing: Metrics.spacingMd

        RowLayout {
            Layout.fillWidth: true
            spacing: Metrics.spacingMd

            ColumnLayout {
                Layout.fillWidth: true
                spacing: Metrics.spacing2xs

                Text {
                    text: qsTr("TRANSACTION HISTORY")
                    color: Colors.foreground
                    font: Theme.fontTitle
                    textFormat: Text.PlainText
                    Accessible.role: Accessible.Heading
                    Accessible.name: text
                }

                Text {
                    Layout.fillWidth: true
                    text: qsTr("LATEST %1 COMPLETED CREDIT LEDGER ENTRIES. PENDING ORDERS APPEAR SEPARATELY ABOVE.").arg(root.billing.transactions.length)
                    color: Colors.mutedForeground
                    font: Theme.fontSmall
                    wrapMode: Text.WordWrap
                    textFormat: Text.PlainText
                    Accessible.ignored: true
                }
            }

            SecondaryButton {
                objectName: "billingRefreshLedgerButton"
                text: qsTr("REFRESH")
                busy: root.billing.ledgerLoading
                onClicked: root.billing.refreshLedger()
            }
        }

        BusyIndicator {
            Layout.alignment: Qt.AlignHCenter
            visible: root.billing.ledgerLoading && !root.billing.ledgerLoaded
            running: visible
            size: Metrics.iconXl
            strokeWidth: Metrics.borderWidthStrong
            text: qsTr("LOADING TRANSACTION HISTORY")
        }

        ErrorState {
            Layout.fillWidth: true
            visible: root.billing.ledgerError.length > 0
            framed: false
            title: qsTr("TRANSACTION HISTORY COULD NOT BE LOADED")
            message: root.billing.ledgerError
            retryBusy: root.billing.ledgerLoading
            onRetry: root.billing.refreshLedger()
        }

        EmptyState {
            Layout.fillWidth: true
            visible: root.billing.ledgerLoaded && root.billing.transactions.length === 0
            framed: false
            title: qsTr("NO TRANSACTIONS FOUND")
            body: qsTr("COMPLETED PURCHASES, CREDIT USAGE, BONUSES, AND OTHER SERVER-RECORDED BALANCE CHANGES WILL APPEAR HERE. NO INVOICE OR RECEIPT IS FABRICATED FOR LEDGER ENTRIES.")
        }

        GridLayout {
            Layout.fillWidth: true
            visible: !root.compact && root.billing.transactions.length > 0
            columns: 5
            columnSpacing: Metrics.spacingMd
            rowSpacing: 0
            Accessible.ignored: true

            Text {
                Layout.preferredWidth: Metrics.contentWidthNarrow * 0.4
                text: qsTr("DATE")
                color: Colors.mutedForeground
                font: Theme.fontLabel
                textFormat: Text.PlainText
            }

            Text {
                Layout.fillWidth: true
                text: qsTr("DETAILS")
                color: Colors.mutedForeground
                font: Theme.fontLabel
                textFormat: Text.PlainText
            }

            Text {
                Layout.preferredWidth: Metrics.contentWidth / 5
                text: qsTr("REFERENCE")
                color: Colors.mutedForeground
                font: Theme.fontLabel
                textFormat: Text.PlainText
            }

            Text {
                Layout.preferredWidth: Metrics.contentWidth / 7
                text: qsTr("CREDITS")
                color: Colors.mutedForeground
                font: Theme.fontLabel
                horizontalAlignment: Text.AlignRight
                textFormat: Text.PlainText
            }

            Text {
                Layout.preferredWidth: Metrics.contentWidth / 7
                text: qsTr("BALANCE")
                color: Colors.mutedForeground
                font: Theme.fontLabel
                horizontalAlignment: Text.AlignRight
                textFormat: Text.PlainText
            }
        }

        Repeater {
            model: root.billing.transactions

            delegate: Rectangle {
                id: transaction

                required property var modelData
                required property int index

                Layout.fillWidth: true
                implicitHeight: transactionLayout.implicitHeight + 2 * Metrics.spacingMd
                color: index % 2 === 0 ? Colors.secondary : Colors.transparent
                border.color: Colors.borderSubtle
                border.width: Metrics.borderWidth
                radius: Metrics.radiusSm
                Accessible.role: Accessible.Grouping
                Accessible.name: root.entryTitle(modelData)
                Accessible.description: qsTr("%1. %2 CREDITS. BALANCE AFTER: %3")
                        .arg(root.formatDate(modelData.created_at || modelData.createdAt))
                        .arg(root.formatCredits(modelData.delta, true))
                        .arg(root.hasBalanceAfter(modelData) ? root.formatCredits(modelData.balance_after, false) : qsTr("NOT RECORDED"))

                GridLayout {
                    id: transactionLayout

                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.margins: Metrics.spacingMd
                    columns: root.compact ? 2 : 5
                    columnSpacing: Metrics.spacingMd
                    rowSpacing: Metrics.spacingSm

                    Text {
                        Layout.row: 0
                        Layout.column: 0
                        Layout.fillWidth: root.compact
                        Layout.preferredWidth: root.compact ? -1 : Metrics.contentWidthNarrow * 0.4
                        text: root.formatDate(transaction.modelData.created_at || transaction.modelData.createdAt)
                        color: Colors.mutedForeground
                        font: Theme.fontSmall
                        elide: Text.ElideRight
                        textFormat: Text.PlainText
                        Accessible.ignored: true
                    }

                    Text {
                        Layout.row: 0
                        Layout.column: root.compact ? 1 : 3
                        Layout.fillWidth: root.compact
                        Layout.preferredWidth: root.compact ? -1 : Metrics.contentWidth / 7
                        text: root.formatCredits(transaction.modelData.delta, true)
                        color: Number(transaction.modelData.delta) > 0 ? Colors.success : Colors.foreground
                        font: Theme.fontStrong
                        horizontalAlignment: Text.AlignRight
                        elide: Text.ElideRight
                        textFormat: Text.PlainText
                        Accessible.ignored: true
                    }

                    ColumnLayout {
                        Layout.row: root.compact ? 1 : 0
                        Layout.column: root.compact ? 0 : 1
                        Layout.columnSpan: root.compact ? 2 : 1
                        Layout.fillWidth: true
                        spacing: Metrics.spacing2xs

                        Text {
                            Layout.fillWidth: true
                            text: root.entryTitle(transaction.modelData)
                            color: Colors.foreground
                            font: Theme.fontStrong
                            wrapMode: Text.WordWrap
                            textFormat: Text.PlainText
                            Accessible.ignored: true
                        }

                        Text {
                            Layout.fillWidth: true
                            visible: String(transaction.modelData.note || "").trim().length > 0
                            text: root.kindLabel(transaction.modelData.kind || transaction.modelData.type)
                            color: Colors.mutedForeground
                            font: Theme.fontSmall
                            elide: Text.ElideRight
                            textFormat: Text.PlainText
                            Accessible.ignored: true
                        }
                    }

                    Text {
                        Layout.row: root.compact ? 2 : 0
                        Layout.column: root.compact ? 0 : 4
                        Layout.columnSpan: root.compact ? (String(transaction.modelData.ref_id || transaction.modelData.refId || "").length > 0 ? 1 : 2) : 1
                        Layout.preferredWidth: root.compact ? -1 : Metrics.contentWidth / 7
                        Layout.fillWidth: root.compact
                        text: root.hasBalanceAfter(transaction.modelData)
                                ? qsTr("BALANCE %1").arg(root.formatCredits(transaction.modelData.balance_after, false))
                                : qsTr("BALANCE NOT RECORDED")
                        color: Colors.mutedForeground
                        font: Theme.fontSmall
                        horizontalAlignment: root.compact ? Text.AlignLeft : Text.AlignRight
                        elide: Text.ElideRight
                        textFormat: Text.PlainText
                        Accessible.ignored: true
                    }

                    Text {
                        Layout.row: root.compact ? 2 : 0
                        Layout.column: root.compact ? 1 : 2
                        Layout.fillWidth: root.compact
                        Layout.preferredWidth: root.compact ? -1 : Metrics.contentWidth / 5
                        visible: String(transaction.modelData.ref_id || transaction.modelData.refId || "").length > 0
                        text: String(transaction.modelData.ref_id || transaction.modelData.refId || "")
                        color: Colors.mutedForeground
                        font: Theme.fontMonoSmall
                        horizontalAlignment: root.compact ? Text.AlignRight : Text.AlignLeft
                        elide: Text.ElideMiddle
                        textFormat: Text.PlainText
                        Accessible.name: qsTr("TRANSACTION REFERENCE %1").arg(text)
                    }
                }
            }
        }
    }
}
