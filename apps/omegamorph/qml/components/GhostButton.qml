import QtQuick
import OmegaMorph

PrimaryButton {
    normalBackground: Colors.transparent
    hoveredBackground: Qt.alpha(Colors.mutedForeground, 0.5)
    selectedBackground: Colors.secondary
    foregroundColor: Colors.foreground
    hoveredForegroundColor: Colors.primary
    selectedForegroundColor: Colors.foreground
    selectionBorder: false
}
