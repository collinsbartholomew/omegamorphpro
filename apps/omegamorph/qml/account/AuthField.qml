import OmegaMorph
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

FocusScope {
    id: root

    property string label: ""
    property string placeholderText: ""
    property string errorText: ""
    property string accessibleName: ""
    property string accessibleDescription: ""
    property alias text: input.text
    property bool password: false
    property bool passwordVisible: false
    property int inputMethodHints: Qt.ImhNoPredictiveText
    property int maximumLength: 0
    readonly property int effectiveMaximumLength: root.maximumLength > 0 ? root.maximumLength : -1

    signal edited(string value)
    signal accepted()

    function focusInput() {
        input.forceActiveFocus(Qt.OtherFocusReason)
    }

    function clear() {
        input.clear()
    }

    implicitWidth: Metrics.contentWidthNarrow
    implicitHeight: layout.implicitHeight
    Accessible.ignored: true

    ColumnLayout {
        id: layout

        anchors.left: parent.left
        anchors.right: parent.right
        spacing: Metrics.spacingSm

        Text {
            Layout.fillWidth: true
            text: root.label
            color: Colors.foreground
            font: Theme.fontStrong
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            Accessible.ignored: true
        }

        Item {
            Layout.fillWidth: true
            Layout.preferredHeight: Metrics.controlHeightTouch

            TextField {
                id: input

                anchors.fill: parent
                enabled: root.enabled
                placeholderText: root.placeholderText
                echoMode: root.password && !root.passwordVisible ? TextInput.Password : TextInput.Normal
                inputMethodHints: root.inputMethodHints
                maximumLength: root.effectiveMaximumLength
                leftPadding: Metrics.fieldPaddingHorizontal
                rightPadding: root.password ? Metrics.spacing5xl : Metrics.fieldPaddingHorizontal
                Accessible.name: root.accessibleName.length > 0 ? root.accessibleName : root.label
                Accessible.description: root.errorText.length > 0 ? root.errorText : root.accessibleDescription
                Accessible.passwordEdit: false
                onTextEdited: root.edited(text)
                onAccepted: root.accepted()
            }

            GhostButton {
                anchors.right: parent.right
                anchors.rightMargin: Metrics.spacing2xs
                anchors.verticalCenter: parent.verticalCenter
                width: Metrics.spacing5xl - Metrics.spacingSm
                height: Metrics.minimumTouchTarget
                visible: root.password
                enabled: root.enabled
                compact: true
                text: root.passwordVisible ? qsTr("Hide") : qsTr("Show")
                accessibleName: root.passwordVisible ? qsTr("Hide password") : qsTr("Show password")
                accessibleDescription: qsTr("Changes only the visibility of the text in this field")
                onClicked: root.passwordVisible = !root.passwordVisible
            }
        }

        Text {
            Layout.fillWidth: true
            visible: root.errorText.length > 0
            text: root.errorText
            color: Colors.destructive
            font: Theme.fontSmall
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            Accessible.role: Accessible.AlertMessage
            Accessible.name: root.errorText
        }
    }
}
