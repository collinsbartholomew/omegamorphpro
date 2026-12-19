pragma Singleton
import QtQuick

/**
 * OmegaMorph "Obsidian Hex" design tokens — pure black/white monochrome canvas
 * with honeycomb line-work as the signature texture. White is the single
 * accent (inverted solid CTAs, hairline borders, hex cells); the only hues
 * left in the system are the functional status semantics (success/warning/
 * error/info) and third-party brand glyphs.
 *
 * Token NAMES are API: never rename, only revalue. Values track the LiveMorph
 * reference system (surfaceBase #000000 through surfaceHover #222222) so both
 * products render one design language.
 */
QtObject {
    id: root

    readonly property color background: "#000000"
    readonly property color foreground: "#ffffff"
    readonly property color card: "#080808"
    readonly property color cardForeground: root.foreground
    readonly property color popover: "#101010"
    readonly property color popoverForeground: root.foreground
    readonly property color sidebar: "#080808"
    readonly property color sidebarForeground: root.foreground
    readonly property color primary: "#ffffff"
    readonly property color primaryForeground: "#000000"
    readonly property color textOnPrimary: root.primaryForeground
    readonly property color primaryHover: "#ffffff"
    readonly property color primaryPressed: "#a3a3a3"
    readonly property color primaryMuted: "#29ffffff"
    readonly property color secondary: "#181818"
    readonly property color secondaryForeground: root.foreground
    readonly property color muted: "#181818"
    readonly property color mutedSurface: root.muted
    readonly property color mutedForeground: "#87919b"
    readonly property color accent: "#ffffff"
    readonly property color accentForeground: root.primaryForeground
    readonly property color textOnAccent: root.accentForeground
    readonly property color accentHover: "#ffffff"
    readonly property color accentPressed: "#a3a3a3"
    readonly property color accentMuted: "#29ffffff"
    readonly property color destructive: "#fb7185"
    readonly property color destructiveForeground: "#000000"
    readonly property color destructiveMuted: "#22fb7185"
    readonly property color border: "#303030"
    readonly property color borderSubtle: "#1d1d1d"
    readonly property color borderStrong: "#6a747d"
    readonly property color input: "#6a747d"
    readonly property color inputBorder: root.input
    readonly property color inputBackground: root.card
    readonly property color inputForeground: root.foreground
    readonly property color ring: "#78838e"
    readonly property color textCloud: "#fafafa"
    readonly property color textDim: "#707070"
    readonly property color textPrimary: root.foreground
    readonly property color textSecondary: "#b8b8b8"
    readonly property color textMuted: root.mutedForeground
    readonly property color textDisabled: root.textDim
    readonly property color textInverse: root.primaryForeground
    readonly property color placeholder: root.mutedForeground
    readonly property color hairline: "#1d1d1d"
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
    readonly property color surfaceHover: "#222222"
    readonly property color surfaceActive: "#2c2c2c"
    readonly property color surfaceSelected: root.secondary
    readonly property color surfaceFocus: "#0c0c0c"
    readonly property color surfaceDisabled: "#101010"
    readonly property color disabledSurface: root.surfaceDisabled
    readonly property color disabledForeground: root.textDisabled
    readonly property color disabledBorder: root.border
    readonly property color hoverOverlay: "#0dffffff"
    readonly property color pressedOverlay: "#1affffff"
    readonly property color selectedOverlay: root.accentMuted
    readonly property color focusRing: root.ring
    readonly property color focusRingStrong: root.info
    readonly property color selectionBackground: "#99ffffff"
    readonly property color selectionForeground: "#000000"

    readonly property color sidebarPrimary: root.accent
    readonly property color sidebarPrimaryForeground: root.accentForeground
    readonly property color sidebarAccent: "#26000000"
    readonly property color sidebarAccentForeground: root.foreground
    readonly property color sidebarBorder: root.border
    readonly property color sidebarRing: root.ring

    readonly property color success: "#34d399"
    readonly property color successStrong: "#2bb583"
    readonly property color successMuted: "#2234d399"
    readonly property color warning: "#fbbf24"
    readonly property color warningStrong: "#d9a326"
    readonly property color warningMuted: "#22fbbf24"
    readonly property color error: root.destructive
    readonly property color errorStrong: "#f85f74"
    readonly property color errorMuted: root.destructiveMuted
    readonly property color info: "#38bdf8"
    readonly property color infoMuted: "#2238bdf8"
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

    readonly property color scrim: "#a6000000"
    readonly property color scrimSoft: "#a6000000"
    readonly property color white: "#ffffff"
    readonly property color black: "#000000"
    readonly property color transparent: "#00000000"

    readonly property color secondaryMuted: "#cc181818"
    readonly property color destructiveSoftMuted: "#99fb7185"
    readonly property color destructiveStrongMuted: "#bffb7185"
    readonly property color blackHoverMuted: "#14000000"
    readonly property color blackPressedMuted: "#1f000000"
    readonly property color blackSoftMuted: "#8c000000"
    readonly property color blackStrongMuted: "#99000000"
    readonly property color whiteSubtleMuted: "#1affffff"
    readonly property color whiteMuted: "#e6ffffff"

    // Honeycomb signature texture, ported from
    // apps/livemorph/qml/theme/Colors.qml:210-214.
    readonly property color honeycombLine: "#16ffffff"
    readonly property color honeycombLineStrong: "#38ffffff"
    readonly property color honeycombLineFaint: "#0bffffff"
    readonly property color honeycombFill: "#08ffffff"
    readonly property color honeycombCell: "#ffffff"
}