import QtQuick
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
    hoveredForegroundColor: Colors.foreground
    selectedBackground: Colors.accent
    selectedForegroundColor: Colors.textOnAccent

    // Icon-only actions carry no visible label, so the glyph is the last
    // fallback in the accessible-name chain instead of the button text.
    Accessible.name: accessibleName.length > 0 ? accessibleName
                     : text.length > 0 ? text
                     : iconText.length > 0 ? iconText
                     : ""
}