pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Layouts

ColumnLayout {
    id: root

    property string planText: ""
    property string statusText: ""
    property string statusKind: "idle"
    property string maskedSecret: ""
    property string secretHelp: ""
    property string activatedText: ""
    property string expiryText: ""
    property string expiryDetail: ""
    property string deviceText: ""
    property string totalCreditsText: ""
    property string purchasedCreditsText: ""
    property string bonusCreditsText: ""
    property bool creditsAvailable: false
    property bool creditsLoading: false
    property bool statusLoading: false
    property var recordRows: []

    property real totalCredits: Billing.totalCredits
    property int lowCreditThreshold: Billing.lowCreditThreshold
    property int criticalCreditThreshold: Billing.criticalCreditThreshold
    readonly property color totalCreditsColor: root.creditsAvailable
            && root.totalCredits <= root.criticalCreditThreshold ? Colors.statusError
            : root.creditsAvailable && root.totalCredits < root.lowCreditThreshold ? Colors.statusWarning
            : Colors.foreground

    signal revalidateRequested()

    readonly property bool compact: width < Metrics.mobileBreakpoint

    objectName: "accessKeysLicenseDetails"
    spacing: Metrics.spacingLg
    Accessible.role: Accessible.Grouping
    Accessible.name: qsTr("Current product license")
    Accessible.description: root.statusText

    Card {
        Layout.fillWidth: true
        contentPadding: Metrics.cardPadding
        implicitHeight: summaryLayout.implicitHeight + 2 * contentPadding
        Accessible.name: qsTr("License and credit summary")

        ColumnLayout {
            id: summaryLayout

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
                        Layout.fillWidth: true
                        text: qsTr("Current product license")
                        color: Colors.foreground
                        font: Theme.fontTitle
                        wrapMode: Text.WordWrap
                        textFormat: Text.PlainText
                        Accessible.ignored: true
                    }

                    Text {
                        Layout.fillWidth: true
                        text: qsTr("Reconciled with the server for this account and device")
                        color: Colors.mutedForeground
                        font: Theme.fontSmall
                        wrapMode: Text.WordWrap
                        textFormat: Text.PlainText
                        Accessible.ignored: true
                    }
                }

                BusyIndicator {
                    visible: root.statusLoading
                    running: visible
                    size: Metrics.iconMd
                    strokeWidth: Metrics.borderWidthStrong
                    Accessible.name: qsTr("Revalidating license")
                }

                StatusPill {
                    status: root.statusKind
                    text: root.statusText
                    maxWidth: root.compact ? Metrics.sidebarWidth : Metrics.contentWidthNarrow
                }
            }

            GridLayout {
                Layout.fillWidth: true
                columns: root.compact ? 1 : 3
                columnSpacing: Metrics.spacingXl
                rowSpacing: Metrics.spacingLg

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: Metrics.spacing2xs

                    Text {
                        text: qsTr("Plan")
                        color: Colors.mutedForeground
                        font: Theme.fontLabel
                        textFormat: Text.PlainText
                        Accessible.ignored: true
                    }

                    Text {
                        Layout.fillWidth: true
                        text: root.planText
                        color: Colors.foreground
                        font: Theme.fontTitle
                        wrapMode: Text.WordWrap
                        textFormat: Text.PlainText
                        Accessible.name: qsTr("Plan: %1").arg(root.planText)
                    }
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: Metrics.spacing2xs

                    Text {
                        text: qsTr("Available credits")
                        color: Colors.mutedForeground
                        font: Theme.fontLabel
                        textFormat: Text.PlainText
                        Accessible.ignored: true
                    }

                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Metrics.spacingSm

                        Text {
                            objectName: "licenseTotalCredits"

                            Layout.fillWidth: true
                            text: root.creditsAvailable ? root.totalCreditsText : "—"
                            color: root.totalCreditsColor
                            font: Theme.fontTitle
                            elide: Text.ElideRight
                            textFormat: Text.PlainText
                            Accessible.name: root.creditsAvailable
                                    ? qsTr("%1 credits available").arg(root.totalCreditsText)
                                    : qsTr("Credit balance unavailable")
                        }

                        BusyIndicator {
                            visible: root.creditsLoading
                            running: visible
                            size: Metrics.iconSm
                            strokeWidth: Metrics.borderWidthStrong
                            Accessible.name: qsTr("Refreshing credit balance")
                        }
                    }

                    Text {
                        Layout.fillWidth: true
                        visible: root.creditsAvailable
                        text: qsTr("%1 purchased · %2 bonus").arg(root.purchasedCreditsText).arg(root.bonusCreditsText)
                        color: Colors.mutedForeground
                        font: Theme.fontSmall
                        wrapMode: Text.WordWrap
                        textFormat: Text.PlainText
                        Accessible.ignored: true
                    }

                    Text {
                        objectName: "licenseOutOfCreditsNudge"

                        Layout.fillWidth: true
                        visible: root.creditsAvailable && root.totalCredits <= 0
                        text: qsTr("You're out of credits — top up to keep morphing.")
                        color: Colors.statusWarning
                        font: Theme.fontSmall
                        wrapMode: Text.WordWrap
                        textFormat: Text.PlainText
                        Accessible.ignored: true
                    }
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: Metrics.spacing2xs

                    Text {
                        text: qsTr("Device activation")
                        color: Colors.mutedForeground
                        font: Theme.fontLabel
                        textFormat: Text.PlainText
                        Accessible.ignored: true
                    }

                    Text {
                        Layout.fillWidth: true
                        text: root.deviceText
                        color: Colors.foreground
                        font: Theme.fontStrong
                        wrapMode: Text.WordWrap
                        textFormat: Text.PlainText
                        Accessible.name: qsTr("Device activation: %1").arg(root.deviceText)
                    }
                }
            }

            Rectangle {
                Layout.fillWidth: true
                implicitHeight: secretColumn.implicitHeight + 2 * Metrics.spacingMd
                color: Colors.secondary
                radius: Metrics.radiusMd
                border.width: Metrics.borderWidth
                border.color: Colors.border
                Accessible.role: Accessible.Grouping
                Accessible.name: qsTr("Masked license key")
                Accessible.description: root.secretHelp

                ColumnLayout {
                    id: secretColumn

                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.margins: Metrics.spacingMd
                    spacing: Metrics.spacingXs

                    Text {
                        text: qsTr("Secret key")
                        color: Colors.mutedForeground
                        font: Theme.fontLabel
                        textFormat: Text.PlainText
                        Accessible.ignored: true
                    }

                    Text {
                        Layout.fillWidth: true
                        text: root.maskedSecret
                        color: Colors.textCloud
                        font: Theme.fontMono
                        wrapMode: Text.WrapAnywhere
                        textFormat: Text.PlainText
                        Accessible.name: root.maskedSecret
                        Accessible.description: root.secretHelp
                    }

                    Text {
                        Layout.fillWidth: true
                        text: root.secretHelp
                        color: Colors.mutedForeground
                        font: Theme.fontSmall
                        lineHeight: Theme.leadingNormal
                        wrapMode: Text.WordWrap
                        textFormat: Text.PlainText
                        Accessible.ignored: true
                    }
                }
            }
        }
    }

    SectionHeader {
        Layout.fillWidth: true
        title: qsTr("License record")
        description: qsTr("Server-backed fields are shown where the product-license contract provides them. Unsupported source fields remain explicit.")

        SecondaryButton {
            objectName: "accessKeysRecordRevalidateButton"
            text: qsTr("Revalidate")
            implicitHeight: Metrics.minimumTouchTarget
            busy: root.statusLoading
            compact: true
            accessibleDescription: qsTr("Reconcile this license and refresh the account credit balance")
            onClicked: root.revalidateRequested()
        }
    }

    Card {
        Layout.fillWidth: true
        contentPadding: Metrics.cardPaddingCompact
        implicitHeight: recordLayout.implicitHeight + 2 * contentPadding
        Accessible.name: qsTr("Product license fields")

        ColumnLayout {
            id: recordLayout

            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            spacing: Metrics.spacingNone

            Repeater {
                model: root.recordRows

                delegate: ColumnLayout {
                    id: recordRow

                    required property var modelData
                    required property int index

                    Layout.fillWidth: true
                    spacing: Metrics.spacingNone
                    Accessible.role: Accessible.Grouping
                    Accessible.name: modelData.label
                    Accessible.description: modelData.value

                    GridLayout {
                        Layout.fillWidth: true
                        Layout.topMargin: recordRow.index === 0 ? Metrics.spacingNone : Metrics.spacingMd
                        Layout.bottomMargin: Metrics.spacingMd
                        columns: root.compact ? 1 : 2
                        columnSpacing: Metrics.spacingLg
                        rowSpacing: Metrics.spacing2xs

                        Text {
                            Layout.fillWidth: root.compact
                            Layout.preferredWidth: root.compact ? recordRow.width : Metrics.sidebarWidth
                            text: recordRow.modelData.label
                            color: Colors.mutedForeground
                            font: Theme.fontBody
                            wrapMode: Text.WordWrap
                            textFormat: Text.PlainText
                            Accessible.ignored: true
                        }

                        Text {
                            Layout.fillWidth: true
                            text: recordRow.modelData.value
                            color: recordRow.modelData.unavailable === true ? Colors.warning : Colors.foreground
                            font: recordRow.modelData.monospace === true ? Theme.fontMonoSmall : Theme.fontBody
                            wrapMode: Text.WordWrap
                            textFormat: Text.PlainText
                            Accessible.ignored: true
                        }
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        visible: recordRow.index < root.recordRows.length - 1
                        implicitHeight: Metrics.dividerHeight
                        color: Colors.divider
                        Accessible.ignored: true
                    }
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                Layout.topMargin: Metrics.spacingSm
                spacing: Metrics.spacing2xs
                visible: root.activatedText.length > 0 || root.expiryText.length > 0

                Text {
                    Layout.fillWidth: true
                    visible: root.expiryDetail.length > 0
                    text: root.expiryDetail
                    color: Colors.mutedForeground
                    font: Theme.fontSmall
                    wrapMode: Text.WordWrap
                    textFormat: Text.PlainText
                    Accessible.name: root.expiryDetail
                }
            }
        }
    }
}
