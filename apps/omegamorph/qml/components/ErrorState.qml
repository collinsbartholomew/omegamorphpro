import OmegaMorph
import QtQuick
import QtQuick.Layouts

Item {
    id: root

    property string title: qsTr("SOMETHING WENT WRONG")
    property string message: ""
    property string retryText: qsTr("TRY AGAIN")
    property string secondaryText: ""
    property string digest: ""
    // Severity drives the title tone: error (destructive), warning, info.
    property string severity: "error"
    property bool showRetry: true
    property bool retryBusy: false
    property bool framed: true

    readonly property color titleTone: {
        switch (root.severity) {
        case "warning":
            return Colors.statusWarning
        case "info":
            return Colors.accent
        default:
            return Colors.destructive
        }
    }

    signal retry()

    signal secondaryAction()

    implicitWidth: errorContent.implicitWidth
    implicitHeight: errorColumn.implicitHeight

    Accessible.role: Accessible.AlertMessage
    Accessible.name: title
    Accessible.description: message + (root.digest.length > 0 ? " ERROR " + root.digest : "")
    Accessible.focusable: false

    ColumnLayout {
        id: errorColumn

        anchors.fill: parent
        spacing: Metrics.spacingSm

        EmptyState {
            id: errorContent

            Layout.fillWidth: true
            title: root.title
            body: root.message
            actionText: root.showRetry ? root.retryText : ""
            secondaryText: root.secondaryText
            actionBusy: root.retryBusy
            framed: root.framed
            titleColor: root.titleTone
            Accessible.ignored: true

            onAction: root.retry()
            onSecondaryAction: root.secondaryAction()
        }

        // Error digest footer (original error-boundary anatomy:
        // "ERROR <digest>").
        Text {
            Layout.fillWidth: true
            visible: root.digest.length > 0
            text: "ERROR " + root.digest
            color: Colors.mutedForeground
            font.family: Theme.fontMono.family
            font.pixelSize: Theme.fontSmall.pixelSize
            horizontalAlignment: Text.AlignHCenter
            textFormat: Text.PlainText
            Accessible.ignored: true
        }
    }
}