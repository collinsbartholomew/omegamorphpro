pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Dialog {
    id: root

    property var billing: Billing
    property string orderId: ""

    readonly property bool reasonValid: reasonField.text.trim().length >= 10
                                     && reasonField.text.trim().length <= 2000
    readonly property string reasonError: root.reasonValid
            ? ""
            : qsTr("A SENTENCE OR TWO ABOUT WHY YOU'D LIKE A REFUND (10 TO 2000 CHARACTERS).")

    objectName: "billingRefundDialog"
    title: qsTr("REQUEST A REFUND")
    modal: true
    closePolicy: Popup.NoAutoClose
    anchors.centerIn: Overlay.overlay ? Overlay.overlay : parent
    width: Math.min(Metrics.dialogWidth, Math.max(1, (Overlay.overlay ? Overlay.overlay.width : Metrics.windowWidth) - Metrics.spacing2xl))
    height: Math.max(1, Math.min(implicitHeight, Math.max(1, (Overlay.overlay ? Overlay.overlay.height : Metrics.windowHeight) - Metrics.spacing2xl)))
    padding: Metrics.spacingXl

    Overlay.modal: Rectangle {
        color: Colors.scrimSoft
    }

    background: Rectangle {
        color: Colors.popover
        border.color: Colors.border
        border.width: Metrics.borderWidth
        radius: Metrics.radiusBase
        clip: true

        CornerTicks {
            anchors.fill: parent
            inset: Metrics.spacingMd
            tickSize: 10
            thickness: 1
            color: Qt.rgba(Colors.accent.r, Colors.accent.g, Colors.accent.b, 0.4)
            Accessible.ignored: true
        }
    }

    function submit() {
        if (!root.reasonValid || root.billing.refundInFlight)
            return
        // requestRefund's return value only means the request was QUEUED, not
        // that it succeeded. Closing here would hide every later server
        // failure behind a dialog that is already gone, so the dialog stays
        // open and closes only from onRefundSucceeded.
        root.billing.requestRefund(root.orderId, reasonField.text.trim())
    }

    function resetForm() {
        reasonField.text = ""
    }

    onOpened: root.resetForm()

    ColumnLayout {
        anchors.fill: parent
        spacing: Metrics.spacingLg

        Text {
            Layout.fillWidth: true
            text: qsTr("REQUEST A REFUND")
            color: Colors.foreground
            font: Theme.fontTitle
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            Accessible.role: Accessible.Heading
            Accessible.name: text
        }

        Text {
            Layout.fillWidth: true
            text: qsTr("REFUNDS OPEN A TICKET FOR THE OPERATIONS TEAM TO REVIEW. THE ORDER IS NOT REFUNDED IMMEDIATELY.")
            color: Colors.mutedForeground
            font: Theme.fontBody
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            Accessible.ignored: true
        }

        TextArea {
            id: reasonField

            objectName: "refundReasonField"
            Layout.fillWidth: true
            Layout.fillHeight: true
            wrapMode: Text.Wrap
            placeholderText: qsTr("A SENTENCE OR TWO ABOUT WHY YOU'D LIKE A REFUND…")
            selectByMouse: true
        }

        Text {
            Layout.fillWidth: true
            visible: reasonField.text.trim().length > 0 && !root.reasonValid
            text: root.reasonError
            color: Colors.destructive
            font: Theme.fontSmall
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            Accessible.role: Accessible.AlertMessage
            Accessible.name: text
        }

        Text {
            Layout.fillWidth: true
            visible: root.billing.refundError.length > 0
            text: root.billing.refundError
            color: Colors.destructive
            font: Theme.fontSmall
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            Accessible.role: Accessible.AlertMessage
            Accessible.name: text
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: Metrics.spacingSm

            Item {
                Layout.fillWidth: true
            }

            SecondaryButton {
                text: qsTr("CANCEL")
                enabled: !root.billing.refundInFlight
                accessibleName: qsTr("CANCEL THE REFUND REQUEST")
                onClicked: root.reject()
            }

            PrimaryButton {
                id: confirmButton

                objectName: "refundRequestButton"
                text: root.billing.refundInFlight ? qsTr("REQUESTING…") : qsTr("REQUEST REFUND")
                enabled: root.reasonValid && !root.billing.refundInFlight
                accessibleName: qsTr("REQUEST REFUND")
                onClicked: root.submit()
            }
        }
    }

    Connections {
        target: root.billing
        function onRefundSucceeded(message) {
            if (message.length > 0)
                App.notify(message, "success")
            else
                App.notify(qsTr("REFUND REQUEST SUBMITTED. WE'LL REVIEW IT SHORTLY."), "success")
        }
    }
}