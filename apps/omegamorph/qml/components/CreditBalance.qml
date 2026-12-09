import OmegaMorph
import QtQuick
import QtQuick.Controls
import QtQuick.Shapes

Control {
    id: root

    property real credits: Billing.totalCredits
    property int lowCreditThreshold: Billing.lowCreditThreshold
    property int criticalCreditThreshold: Billing.criticalCreditThreshold
    property bool showLabel: false
    property bool showIcon: !root.showLabel
    property real maxWidth: 260
    // A phone build is a touch surface even when its window reports a wide
    // width, so the form factor comes from the platform as well as the shell.
    property bool compact: Platform.mobile || App.windowWidth < Metrics.mobileBreakpoint
    readonly property string formattedCredits: formatCredits(root.credits)
    readonly property bool outOfCredits: root.credits <= 0
    readonly property color creditsColor: root.credits <= root.criticalCreditThreshold ? Colors.statusError
            : root.credits < root.lowCreditThreshold ? Colors.statusWarning
            : root.showLabel ? Colors.mutedForeground : Colors.foreground

    objectName: "creditBalance"
    implicitWidth: Math.min(root.maxWidth, contentRow.implicitWidth)
    implicitHeight: root.compact ? Metrics.minimumTouchTarget : Metrics.badgeHeight
    padding: 0
    focusPolicy: Qt.NoFocus
    hoverEnabled: false
    background: null

    Accessible.role: Accessible.StaticText
    Accessible.name: qsTr("%1 credits").arg(root.formattedCredits)

    function formatCredits(value) {
        const numericValue = Number(value);
        if (!Number.isFinite(numericValue))
            return "0";
        const factor = root.showLabel ? 1000 : 1;
        const rounded = Math.round(numericValue * factor) / factor;
        const negative = rounded < 0;
        const parts = Math.abs(rounded).toString().split(".");
        const digits = parts[0];
        let formatted = "";
        for (let index = 0; index < digits.length; ++index) {
            if (index > 0 && (digits.length - index) % 3 === 0)
                formatted += ",";
            formatted += digits.charAt(index);
        }
        if (parts.length > 1)
            formatted += "." + parts[1];
        return negative ? "-" + formatted : formatted;
    }

    contentItem: Row {
        id: contentRow

        anchors.centerIn: parent
        width: Math.min(implicitWidth, root.width)
        spacing: root.showIcon ? Metrics.spacing2xs : 0
        clip: true

        Shape {
            id: creditIcon

            width: Metrics.iconSm
            height: Metrics.iconSm
            visible: root.showIcon
            anchors.verticalCenter: parent.verticalCenter
            transform: Scale {
                xScale: creditIcon.width / 11
                yScale: creditIcon.width / 11
            }

            Accessible.ignored: true

            ShapePath {
                fillColor: Colors.accent
                strokeColor: Colors.transparent
                fillRule: ShapePath.OddEvenFill

                PathSvg {
                    path: "M5.75115 0.17205 C6.06894 -0.191068 6.6664 0.0623636 6.62615 0.543144 L6.39862 3.23162 H9.9494 C10.3787 3.23162 10.6084 3.73639 10.3264 4.05975 L4.6994 10.4963 C4.38155 10.8597 3.78475 10.6063 3.82537 10.1252 L4.05291 7.43767 H0.501154 C0.0718251 7.43767 -0.158027 6.93193 0.124201 6.60857 Z"
                }
            }
        }

        Text {
            objectName: "creditBalanceValue"

            anchors.verticalCenter: parent.verticalCenter
            width: Math.min(implicitWidth, Math.max(0, Math.min(root.width, root.maxWidth)
                    - (creditIcon.visible ? creditIcon.width + contentRow.spacing : 0)))
            text: root.outOfCredits ? qsTr("You're out of credits — top up to keep morphing.")
                    : root.showLabel ? qsTr("Credits: %1").arg(root.formattedCredits) : root.formattedCredits
            color: root.creditsColor
            font.family: Theme.fontFamilyBody
            font.pixelSize: root.showLabel ? Theme.fontSizeSmall : Theme.fontSizeBody
            font.weight: root.showLabel ? Theme.fontWeightRegular : Theme.fontWeightMedium
            elide: Text.ElideRight
            textFormat: Text.PlainText

            Accessible.ignored: true
        }
    }
}
