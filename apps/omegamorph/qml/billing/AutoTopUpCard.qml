pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Card {
    id: root

    property var billing: Billing
    property bool draftEnabled: root.billing.autoTopUpEnabled === true
    readonly property bool autoTopUpLoading: root.billing.autoTopUpLoading === true
    readonly property bool serverEnabled: root.billing.autoTopUpEnabled === true
    readonly property real autoTopUpThreshold: root.billing.autoTopUpThreshold !== undefined
            ? Number(root.billing.autoTopUpThreshold) : 500
    readonly property real autoTopUpAmount: root.billing.autoTopUpAmount !== undefined
            ? Number(root.billing.autoTopUpAmount) : 0
    readonly property string autoTopUpError: root.billing.autoTopUpError !== undefined
            && root.billing.autoTopUpError !== null ? String(root.billing.autoTopUpError) : ""

    objectName: "billingAutoTopUp"
    contentPadding: Metrics.cardPadding
    implicitHeight: layout.implicitHeight + 2 * contentPadding
    Accessible.name: qsTr("AUTO TOP-UP")
    Accessible.description: qsTr("CONFIGURE AUTOMATIC CREDIT TOP-UP")

    ColumnLayout {
        id: layout

        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        spacing: Metrics.spacingMd

        RowLayout {
            Layout.fillWidth: true
            spacing: Metrics.spacingSm

            Text {
                Layout.fillWidth: true
                text: qsTr("AUTO TOP-UP")
                color: Colors.foreground
                font: Theme.fontTitle
                textFormat: Text.PlainText
                Accessible.role: Accessible.Heading
                Accessible.name: qsTr("AUTO TOP-UP")
            }

            // The original keeps the status beside the switch, not as the
            // card heading.
            Text {
                text: root.draftEnabled ? qsTr("ENABLED") : qsTr("DISABLED")
                color: root.draftEnabled ? Colors.success : Colors.mutedForeground
                font: Theme.fontLabel
                textFormat: Text.PlainText
                Accessible.ignored: true
            }
        }

        Text {
            Layout.fillWidth: true
            text: qsTr("WHEN THE BALANCE RUNS LOW, CREDITS ARE ADDED AUTOMATICALLY.")
            color: Colors.mutedForeground
            font: Theme.fontBody
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            Accessible.ignored: true
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: Metrics.spacingMd

            Text {
                Layout.fillWidth: true
                text: qsTr("AUTO TOP-UP")
                color: Colors.foreground
                font: Theme.fontBody
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
            }

            Switch {
                id: enabledSwitch

                objectName: "autoTopUpEnabledSwitch"
                checked: root.draftEnabled
                onToggled: function(checked) { root.draftEnabled = checked }
                Accessible.name: qsTr("AUTO TOP-UP")
                Accessible.description: qsTr("ENABLE OR DISABLE AUTOMATIC CREDIT TOP-UP")
            }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: Metrics.spacingMd

            Text {
                Layout.fillWidth: true
                text: qsTr("WHEN BALANCE DROPS BELOW")
                color: Colors.foreground
                font: Theme.fontBody
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
            }

            TextField {
                id: thresholdField

                objectName: "autoTopUpThresholdField"
                Layout.preferredWidth: Metrics.fieldWidth / 2
                inputMethodHints: Qt.ImhDigitsOnly
                accessibleName: qsTr("WHEN BALANCE DROPS BELOW")
                accessibleDescription: qsTr("CREDIT BALANCE THAT TRIGGERS AN AUTOMATIC TOP-UP")
                text: String(Math.round(root.autoTopUpThreshold))
                horizontalAlignment: Text.AlignRight
                onEditingFinished: root.validateThreshold()
            }

            Text {
                text: qsTr("CREDITS")
                color: Colors.mutedForeground
                font: Theme.fontBody
                textFormat: Text.PlainText
            }
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: Metrics.spacingMd

            Text {
                Layout.fillWidth: true
                text: qsTr("ADD CREDITS")
                color: Colors.foreground
                font: Theme.fontBody
                wrapMode: Text.WordWrap
                textFormat: Text.PlainText
            }

            TextField {
                id: amountField

                objectName: "autoTopUpAmountField"
                Layout.preferredWidth: Metrics.fieldWidth / 2
                inputMethodHints: Qt.ImhDigitsOnly
                accessibleName: qsTr("ADD CREDITS")
                accessibleDescription: qsTr("NUMBER OF CREDITS TO ADD ON EACH AUTOMATIC TOP-UP")
                text: String(Math.round(root.autoTopUpAmount))
                horizontalAlignment: Text.AlignRight
                onEditingFinished: root.validateAmount()
            }

            Text {
                text: qsTr("CREDITS")
                color: Colors.mutedForeground
                font: Theme.fontBody
                textFormat: Text.PlainText
            }
        }

        Text {
            Layout.fillWidth: true
            visible: root.autoTopUpError.length > 0
            text: root.autoTopUpError
            color: Colors.destructive
            font: Theme.fontSmall
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            Accessible.role: Accessible.AlertMessage
            Accessible.name: text
        }

        RowLayout {
            Layout.fillWidth: true

            Item {
                Layout.fillWidth: true
            }

            PrimaryButton {
                id: saveButton

                objectName: "autoTopUpSaveButton"
                text: qsTr("SAVE")
                enabled: !root.autoTopUpLoading
                accessibleDescription: qsTr("SAVE THE AUTO TOP-UP SETTINGS")
                onClicked: root.save()
            }
        }
    }

    function thresholdValue() {
        const parsed = Number.parseInt(thresholdField.text.trim(), 10)
        if (!Number.isFinite(parsed) || parsed <= 0)
            return 500
        return parsed
    }

    function amountValue() {
        const parsed = Number.parseInt(amountField.text.trim(), 10)
        if (!Number.isFinite(parsed) || parsed <= 0)
            return 0
        return parsed
    }

    function validateThreshold() {
        const parsed = Number.parseInt(thresholdField.text.trim(), 10)
        if (!Number.isFinite(parsed) || parsed <= 0)
            thresholdField.text = String(Math.round(root.autoTopUpThreshold))
    }

    function validateAmount() {
        const parsed = Number.parseInt(amountField.text.trim(), 10)
        if (!Number.isFinite(parsed) || parsed <= 0)
            amountField.text = String(Math.round(root.autoTopUpAmount))
    }

    function save() {
        validateThreshold()
        validateAmount()
        root.billing.saveAutoTopUp(root.draftEnabled, thresholdValue(), amountValue())
    }

    function synchronizeDraft() {
        if (root.autoTopUpLoading)
            return
        root.draftEnabled = root.serverEnabled
        thresholdField.text = String(Math.round(root.autoTopUpThreshold))
        amountField.text = String(Math.round(root.autoTopUpAmount))
    }

    onServerEnabledChanged: root.synchronizeDraft()
    onAutoTopUpThresholdChanged: root.synchronizeDraft()
    onAutoTopUpAmountChanged: root.synchronizeDraft()
    onAutoTopUpLoadingChanged: root.synchronizeDraft()
    Component.onCompleted: root.synchronizeDraft()
}