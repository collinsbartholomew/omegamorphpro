import QtQuick.Controls as Controls
import OmegaMorph

GhostButton {
    implicitWidth: Platform.mobile ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
    implicitHeight: Platform.mobile ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
    leftPadding: 0
    rightPadding: 0
    topPadding: 0
    bottomPadding: 0
    display: Controls.AbstractButton.IconOnly
    foregroundColor: Colors.mutedForeground
    selectedBackground: Colors.accent
    selectedForegroundColor: Colors.textOnAccent
}
