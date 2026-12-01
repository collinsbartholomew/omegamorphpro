import QtQuick
import OmegaMorph

PrimaryButton {
    normalBackground: Colors.secondary
    hoveredBackground: Qt.rgba(Colors.secondary.r, Colors.secondary.g, Colors.secondary.b, 0.8)
    selectedBackground: Colors.accent
    foregroundColor: Colors.foreground
    selectedForegroundColor: Colors.textOnAccent
    selectionBorder: false
}
