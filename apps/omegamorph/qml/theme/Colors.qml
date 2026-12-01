pragma Singleton
import QtQuick

QtObject {
    id: root

    readonly property color background: "#171719"
    readonly property color foreground: "#ffffff"
    readonly property color card: "#1f2225"
    readonly property color cardForeground: root.foreground
    readonly property color popover: "#1f2225"
    readonly property color popoverForeground: root.foreground
    readonly property color sidebar: "#1f2225"
    readonly property color sidebarForeground: root.foreground
    readonly property color primary: "#e5e5e5"
    readonly property color primaryForeground: "#171717"
    readonly property color textOnPrimary: root.primaryForeground
    readonly property color primaryHover: "#f0f0f0"
    readonly property color primaryPressed: "#cccccc"
    readonly property color primaryMuted: "#33e5e5e5"
    readonly property color secondary: "#262a2e"
    readonly property color secondaryForeground: root.foreground
    readonly property color muted: "#262a2e"
    readonly property color mutedSurface: root.muted
    readonly property color mutedForeground: "#87919b"
    readonly property color accent: "#0037ff"
    readonly property color accentForeground: root.foreground
    readonly property color textOnAccent: root.accentForeground
    readonly property color accentHover: "#2548f6"
    readonly property color accentPressed: "#0030dd"
    readonly property color accentMuted: "#330037ff"
    readonly property color destructive: "#ff6568"
    readonly property color destructiveForeground: "#171717"
    readonly property color destructiveMuted: "#33ff6568"
    readonly property color border: "#32373b"
    readonly property color borderSubtle: "#2a2a2a"
    readonly property color borderStrong: "#6a747d"
    readonly property color input: "#6a747d"
    readonly property color inputBorder: root.input
    readonly property color inputBackground: root.card
    readonly property color inputForeground: root.foreground
    readonly property color ring: "#78838e"
    readonly property color textCloud: "#fafafc"
    readonly property color textDim: "#6f6f6f"
    readonly property color textPrimary: root.foreground
    readonly property color textSecondary: "#9aa0a6"
    readonly property color textMuted: root.mutedForeground
    readonly property color textDisabled: root.textDim
    readonly property color textInverse: root.primaryForeground
    readonly property color placeholder: root.mutedForeground
    readonly property color hairline: "#2a2a2a"
    readonly property color divider: root.hairline
    readonly property color chart1: "#92c5ff"
    readonly property color chart2: "#3a81f6"
    readonly property color chart3: "#4877f2"
    readonly property color chart4: "#4b6cf0"
    readonly property color chart5: "#5b6cd8"

    readonly property color surfaceBase: root.background
    readonly property color surfaceRaised: root.card
    readonly property color surfaceOverlay: root.popover
    readonly property color surfaceElevated: root.secondary
    readonly property color surfaceHover: "#2d2e30"
    readonly property color surfaceActive: "#3d3e40"
    readonly property color surfaceSelected: root.secondary
    readonly property color surfaceFocus: "#121212"
    readonly property color surfaceDisabled: "#1a1a1a"
    readonly property color disabledSurface: root.surfaceDisabled
    readonly property color disabledForeground: root.textDisabled
    readonly property color disabledBorder: root.border
    readonly property color hoverOverlay: "#0dffffff"
    readonly property color pressedOverlay: "#1affffff"
    readonly property color selectedOverlay: root.accentMuted
    readonly property color focusRing: root.ring
    readonly property color focusRingStrong: root.info
    readonly property color selectionBackground: "#800037ff"
    readonly property color selectionForeground: root.accentForeground

    readonly property color sidebarPrimary: root.accent
    readonly property color sidebarPrimaryForeground: root.accentForeground
    readonly property color sidebarAccent: "#26000000"
    readonly property color sidebarAccentForeground: root.foreground
    readonly property color sidebarBorder: root.border
    readonly property color sidebarRing: root.ring

    readonly property color success: "#00c758"
    readonly property color successStrong: "#00bb7f"
    readonly property color successMuted: "#3300c758"
    readonly property color warning: "#fcbb00"
    readonly property color warningStrong: "#dd7400"
    readonly property color warningMuted: "#33fcbb00"
    readonly property color error: root.destructive
    readonly property color errorStrong: "#fb2c36"
    readonly property color errorMuted: root.destructiveMuted
    readonly property color info: "#5a9cf4"
    readonly property color infoMuted: "#335a9cf4"
    readonly property color statusSuccess: root.success
    readonly property color statusSuccessMuted: root.successMuted
    readonly property color statusWarning: root.warning
    readonly property color statusWarningMuted: root.warningMuted
    readonly property color statusError: root.error
    readonly property color statusErrorMuted: root.errorMuted
    readonly property color statusInfo: root.info
    readonly property color statusInfoMuted: root.infoMuted
    readonly property color danger: root.destructive
    readonly property color dangerForeground: root.destructiveForeground
    readonly property color link: root.info
    readonly property color linkHover: root.chart1

    readonly property color scrim: "#bf000000"
    readonly property color scrimSoft: "#80000000"
    readonly property color white: "#ffffff"
    readonly property color black: "#000000"
    readonly property color transparent: "#00000000"
}
