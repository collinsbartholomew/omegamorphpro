import QtQuick
import OmegaMorph

PrimaryButton {
    normalBackground: Colors.transparent
    hoveredBackground: Colors.hoverOverlay
    pressedBackground: Colors.pressedOverlay
    selectedBackground: Colors.secondary
    foregroundColor: Colors.foreground
    hoveredForegroundColor: Colors.primary
    selectedForegroundColor: Colors.foreground
    selectionBorder: false
}