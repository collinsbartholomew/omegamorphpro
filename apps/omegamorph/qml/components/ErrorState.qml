import OmegaMorph
import QtQuick

Item {
    id: root

    property string title: qsTr("Something went wrong")
    property string message: ""
    property string retryText: qsTr("Try again")
    property bool showRetry: true
    property bool retryBusy: false
    property bool framed: true

    signal retry()

    implicitWidth: errorContent.implicitWidth
    implicitHeight: errorContent.implicitHeight

    Accessible.role: Accessible.AlertMessage
    Accessible.name: title
    Accessible.description: message
    Accessible.focusable: false

    EmptyState {
        id: errorContent

        anchors.fill: parent
        title: root.title
        body: root.message
        actionText: root.showRetry ? root.retryText : ""
        actionBusy: root.retryBusy
        framed: root.framed
        titleColor: Colors.destructive
        Accessible.ignored: true

        onAction: root.retry()
    }
}
