import QtQuick
import QtTest
import OmegaMorph

TestCase {
    id: root
    name: "ThemeTokens"

    // The token catalogs are the stable public surface of the design
    // system: a token may be added, but an existing token must never be
    // removed or renamed without updating this contract.
    readonly property var requiredColorTokens: [
        "background", "foreground", "card", "cardForeground", "popover",
        "popoverForeground", "sidebar", "sidebarForeground", "primary",
        "primaryForeground", "textOnPrimary", "primaryHover", "primaryPressed",
        "primaryMuted", "secondary", "secondaryForeground", "muted",
        "mutedSurface", "mutedForeground", "accent", "accentForeground",
        "textOnAccent", "accentHover", "accentPressed", "accentMuted",
        "destructive", "destructiveForeground", "destructiveMuted", "border",
        "borderSubtle", "borderStrong", "input", "inputBorder",
        "inputBackground", "inputForeground", "ring", "textCloud", "textDim",
        "textPrimary", "textSecondary", "textMuted", "textDisabled",
        "textInverse", "placeholder", "hairline", "divider", "chart1",
        "chart2", "chart3", "chart4", "chart5", "surfaceBase", "surfaceRaised",
        "surfaceOverlay", "surfaceElevated", "surfaceHover", "surfaceActive",
        "surfaceSelected", "surfaceFocus", "surfaceDisabled", "disabledSurface",
        "disabledForeground", "disabledBorder", "hoverOverlay",
        "pressedOverlay", "selectedOverlay", "focusRing", "focusRingStrong",
        "selectionBackground", "selectionForeground", "sidebarPrimary",
        "sidebarPrimaryForeground", "sidebarAccent", "sidebarAccentForeground",
        "sidebarBorder", "sidebarRing", "success", "successStrong",
        "successMuted", "warning", "warningStrong", "warningMuted", "error",
        "errorStrong", "errorMuted", "info", "infoMuted", "statusSuccess",
        "statusSuccessMuted", "statusWarning", "statusWarningMuted",
        "statusError", "statusErrorMuted", "statusInfo", "statusInfoMuted",
        "danger", "dangerForeground", "link", "linkHover", "scrim", "scrimSoft",
        "white", "black", "transparent"]

    readonly property var requiredMetricTokens: [
        "spacingNone", "spacing2xs", "spacingXs", "spacingSm", "spacingMd",
        "spacingLg", "spacingXl", "spacing2xl", "spacing3xl", "spacing4xl",
        "spacing5xl", "spacing6xl", "radiusNone", "radiusXs", "radiusSm",
        "radiusMd", "radiusBase", "radiusField", "radiusLg", "radiusXl",
        "radiusFull", "radiusPill", "inputRadius", "borderWidth",
        "borderWidthStrong", "focusRingWidth", "focusRingOffset",
        "dividerHeight", "scrollBarSize", "scrollBarMinSize", "iconXs", "iconSm",
        "iconMd", "iconLg", "iconXl", "iconSizeXs", "iconSizeSm", "iconSizeMd",
        "iconSizeLg", "iconSizeXl", "iconStroke", "iconStrokeStrong",
        "controlHeightXs", "controlHeightSm", "controlHeightMd",
        "controlHeightLg", "controlHeight", "controlHeightCompact",
        "controlHeightComfortable", "controlHeightTouch", "buttonHeightSm",
        "buttonHeight", "buttonHeightLg", "inputHeightCompact", "inputHeight",
        "fieldHeight", "rowHeightCompact", "rowHeight", "listItemHeight",
        "tabHeight", "chipHeight", "badgeHeight", "avatarSizeSm", "avatarSizeMd",
        "avatarSizeLg", "switchWidth", "switchHeight", "checkBoxSize",
        "radioButtonSize", "controlPaddingCompact", "controlPadding",
        "controlPaddingTouch", "fieldPaddingHorizontal", "cardPaddingCompact",
        "cardPadding", "pagePaddingMobile", "pagePadding", "pagePaddingWide",
        "sectionGap", "contentGap", "headerHeight", "toolbarHeight",
        "footerHeight", "sidebarWidth", "sidebarCollapsedWidth", "drawerWidth",
        "drawerWidthWide", "dialogWidthSmall", "dialogWidth", "dialogWidthLarge",
        "toastWidth", "tooltipMaxWidth", "mobileBreakpoint", "tabletBreakpoint",
        "desktopBreakpoint", "wideBreakpoint", "breakpointSm", "breakpointMd",
        "breakpointLg", "breakpointXl", "breakpoint2xl", "narrowBreakpoint",
        "contentWidthNarrow", "contentWidth", "contentWidthWide",
        "contentMaxWidth", "videoWidth", "videoHeight", "videoAspectRatio",
        "windowWidth", "windowHeight", "windowMinWidth", "windowMinHeight",
        "mobileWindowMinWidth", "mobileWindowMinHeight", "minimumTargetSize",
        "minimumTouchTarget", "touchTargetMin", "touchTargetSize",
        "desktopTargetMin", "keyboardFocusWidth", "keyboardFocusOffset"]

    readonly property var requiredThemeTokens: [
        "fontFamilyBody", "fontFamilyMono", "fontWeightRegular",
        "fontWeightNormal", "fontWeightMedium", "fontWeightSemibold",
        "fontWeightBold", "fontSizeHero", "fontSizeHeroCompact",
        "fontSizeDisplay", "fontSizeHeadline", "fontSizeHeading",
        "fontSizeTitle", "fontSizeBodyLarge", "fontSizeBody", "fontSizeSmall",
        "fontSizeCaption", "fontSizeMicro", "fontSizeMono", "fontSizeMonoSmall",
        "lineHeightHero", "lineHeightHeroCompact", "lineHeightDisplay",
        "lineHeightHeadline", "lineHeightHeading", "lineHeightTitle",
        "lineHeightBodyLarge", "lineHeightBody", "lineHeightSmall",
        "lineHeightCaption", "lineHeightMicro", "lineHeightMono",
        "lineHeightMonoSmall", "leadingTight", "leadingSnug", "leadingNormal",
        "leadingRelaxed", "trackingDisplay", "trackingTight", "trackingWide",
        "trackingWider", "trackingWidest", "trackingCaption", "fontHero",
        "fontHeroCompact", "fontDisplay", "fontHeadline", "fontHeading",
        "fontTitle", "fontBodyLarge", "fontBody", "fontStrong", "fontButton",
        "fontLabel", "fontSmall", "fontCaption", "fontMicro", "fontMono",
        "fontMonoLarge", "fontMonoSmall", "fontMonoTiny", "disabledOpacity",
        "inactiveOpacity", "hoverOpacity", "pressedOpacity", "focusOpacity",
        "contrastTextMinimum", "contrastLargeTextMinimum", "contrastUiMinimum",
        "zBase", "zRaised", "zSticky", "zHeader", "zSidebar", "zDrawer",
        "zScrim", "zPopover", "zSheet", "zDialog", "zToast", "zTooltip",
        "zLock"]

    function luminance(c) {
        function lin(u) {
            return u <= 0.04045 ? u / 12.92 : Math.pow((u + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * lin(c.r) + 0.7152 * lin(c.g) + 0.0722 * lin(c.b)
    }

    function contrast(a, b) {
        const la = luminance(a)
        const lb = luminance(b)
        return (Math.max(la, lb) + 0.05) / (Math.min(la, lb) + 0.05)
    }

    // Alpha-composites a translucent token over an opaque surface.
    function composite(foreground, background) {
        const alpha = foreground.a
        return Qt.rgba(foreground.r * alpha + background.r * (1 - alpha),
                       foreground.g * alpha + background.g * (1 - alpha),
                       foreground.b * alpha + background.b * (1 - alpha),
                       1)
    }

    function test_color_token_format() {
        const names = ["background", "foreground", "card", "popover", "sidebar", "primary",
                       "secondary", "mutedSurface", "mutedForeground", "accent", "textOnAccent",
                       "destructive", "border", "inputBorder", "hairline", "success", "warning",
                       "error", "info", "scrim", "focusRing", "selectionBackground"]
        for (const name of names) {
            const value = Colors[name]
            verify(value !== undefined, "missing color token " + name)
            const text = String(value)
            verify(/^#[0-9a-fA-F]{6}$/.test(text) || /^#[0-9a-fA-F]{8}$/.test(text),
                   "token " + name + " is not a #rrggbb/#aarrggbb color: " + text)
        }
    }

    function test_color_token_catalog_is_stable() {
        for (const name of root.requiredColorTokens) {
            verify(Colors[name] !== undefined, "color token removed from the catalog: " + name)
            const text = String(Colors[name])
            verify(/^#[0-9a-fA-F]{6}$/.test(text) || /^#[0-9a-fA-F]{8}$/.test(text),
                   "color token is not a #rrggbb/#aarrggbb color: " + name + " = " + text)
        }
    }

    function test_metric_token_catalog_is_stable() {
        for (const name of root.requiredMetricTokens)
            verify(Metrics[name] !== undefined, "metric token removed from the catalog: " + name)
    }

    function test_theme_token_catalog_is_stable() {
        for (const name of root.requiredThemeTokens)
            verify(Theme[name] !== undefined, "theme token removed from the catalog: " + name)
    }

    function test_color_alias_consistency() {
        compare(Colors.textPrimary, Colors.foreground)
        compare(Colors.textSecondary !== undefined, true)
        compare(Colors.textMuted, Colors.mutedForeground)
        compare(Colors.textDisabled, Colors.textDim)
        compare(Colors.error, Colors.destructive)
        compare(Colors.danger, Colors.destructive)
        compare(Colors.statusError, Colors.error)
        compare(Colors.statusSuccess, Colors.success)
        compare(Colors.statusWarning, Colors.warning)
        compare(Colors.statusInfo, Colors.info)
        compare(Colors.divider, Colors.hairline)
        compare(Colors.inputBorder, Colors.input)
        compare(Colors.mutedSurface, Colors.muted)
        compare(Colors.textOnPrimary, Colors.primaryForeground)
        compare(Colors.textOnAccent, Colors.accentForeground)
        compare(Colors.surfaceBase, Colors.background)
        compare(Colors.surfaceRaised, Colors.card)
        compare(Colors.surfaceOverlay, Colors.popover)
        compare(Colors.focusRing, Colors.ring)
        compare(Colors.link, Colors.info)
        compare(Colors.transparent, Qt.rgba(0, 0, 0, 0))

        // Every remaining alias in the catalog must keep pointing at the
        // same canonical token.
        compare(Colors.cardForeground, Colors.foreground)
        compare(Colors.popoverForeground, Colors.foreground)
        compare(Colors.sidebarForeground, Colors.foreground)
        compare(Colors.secondaryForeground, Colors.foreground)
        compare(Colors.inputBackground, Colors.card)
        compare(Colors.inputForeground, Colors.foreground)
        compare(Colors.textInverse, Colors.primaryForeground)
        compare(Colors.placeholder, Colors.mutedForeground)
        compare(Colors.surfaceElevated, Colors.secondary)
        compare(Colors.surfaceSelected, Colors.secondary)
        compare(Colors.disabledSurface, Colors.surfaceDisabled)
        compare(Colors.disabledForeground, Colors.textDisabled)
        compare(Colors.disabledBorder, Colors.border)
        compare(Colors.selectedOverlay, Colors.accentMuted)
        compare(Colors.focusRingStrong, Colors.info)
        compare(Colors.selectionForeground, Colors.accentForeground)
        compare(Colors.sidebarPrimary, Colors.accent)
        compare(Colors.sidebarPrimaryForeground, Colors.accentForeground)
        compare(Colors.sidebarAccentForeground, Colors.foreground)
        compare(Colors.sidebarBorder, Colors.border)
        compare(Colors.sidebarRing, Colors.ring)
        compare(Colors.errorMuted, Colors.destructiveMuted)
        compare(Colors.statusSuccessMuted, Colors.successMuted)
        compare(Colors.statusWarningMuted, Colors.warningMuted)
        compare(Colors.statusErrorMuted, Colors.errorMuted)
        compare(Colors.statusInfoMuted, Colors.infoMuted)
        compare(Colors.dangerForeground, Colors.destructiveForeground)
        compare(Colors.linkHover, Colors.chart1)
    }

    function test_color_contrast_contract() {
        verify(contrast(Colors.foreground, Colors.background) >= Theme.contrastTextMinimum)
        verify(contrast(Colors.textOnAccent, Colors.accent) >= Theme.contrastTextMinimum)
        verify(contrast(Colors.textOnPrimary, Colors.primary) >= Theme.contrastTextMinimum)
        verify(contrast(Colors.mutedForeground, Colors.background) >= Theme.contrastUiMinimum)
        verify(contrast(Colors.destructive, Colors.background) >= Theme.contrastUiMinimum)
        verify(Theme.contrastTextMinimum >= 4.5)
        verify(Theme.contrastLargeTextMinimum >= 3.0)
        verify(Theme.contrastUiMinimum >= 3.0)
        verify(Theme.contrastUiMinimum <= Theme.contrastTextMinimum)
    }

    function test_text_token_contrast_contract() {
        // Body text must reach the text minimum on every surface family.
        const textTokens = ["textPrimary", "textSecondary", "textMuted"]
        const surfaces = [["background", Colors.background], ["card", Colors.card],
                          ["secondary", Colors.secondary], ["popover", Colors.popover],
                          ["sidebar", Colors.sidebar]]
        for (const token of textTokens) {
            for (const surface of surfaces) {
                verify(contrast(Colors[token], surface[1]) >= Theme.contrastTextMinimum,
                       "text token " + token + " is below the text minimum on "
                       + surface[0] + ": " + contrast(Colors[token], surface[1]))
            }
        }
        // Foreground aliases must stay legible on their own surface.
        const foregroundPairs = [["cardForeground", "card"], ["popoverForeground", "popover"],
                                 ["sidebarForeground", "sidebar"], ["primaryForeground", "primary"],
                                 ["accentForeground", "accent"], ["destructiveForeground", "destructive"],
                                 ["inputForeground", "background"], ["inputForeground", "card"],
                                 ["placeholder", "background"], ["link", "background"],
                                 ["link", "card"]]
        for (const pair of foregroundPairs) {
            const ratio = contrast(Colors[pair[0]], Colors[pair[1]])
            verify(ratio >= Theme.contrastTextMinimum,
                   "foreground token " + pair[0] + " is below the text minimum on "
                   + pair[1] + ": " + ratio)
        }
        // A translucent selection surface must stay readable once it is
        // composited over the page background.
        const selection = composite(Colors.selectionBackground, Colors.background)
        verify(contrast(Colors.selectionForeground, selection) >= Theme.contrastTextMinimum,
               "selection foreground is below the text minimum on the composited "
               + "selection surface")
    }

    function test_focus_and_surface_contrast_contract() {
        compare(Colors.focusRing, Colors.ring)
        compare(Colors.focusRingStrong, Colors.info)
        verify(Colors.focusRingStrong !== Colors.focusRing)
        const surfaces = [Colors.background, Colors.card, Colors.secondary]
        for (let index = 0; index < surfaces.length; ++index) {
            verify(contrast(Colors.focusRing, surfaces[index]) >= Theme.contrastUiMinimum,
                   "focus ring contrast is below the UI minimum on surface " + index)
            verify(contrast(Colors.focusRingStrong, surfaces[index]) >= Theme.contrastUiMinimum,
                   "strong focus ring contrast is below the UI minimum on surface " + index)
            verify(contrast(Colors.inputBorder, surfaces[index]) >= Theme.contrastUiMinimum,
                   "input boundary contrast is below the UI minimum on surface " + index)
        }
        verify(contrast(Colors.mutedForeground, Colors.card) >= Theme.contrastTextMinimum)
        verify(contrast(Colors.mutedForeground, Colors.secondary) >= Theme.contrastTextMinimum)
        verify(contrast(Colors.textSecondary, Colors.background) >= Theme.contrastTextMinimum)
        verify(contrast(Colors.textSecondary, Colors.card) >= Theme.contrastTextMinimum)
        // The strong focus ring is used for keyboard focus and must stay
        // clearly visible against the page and card surfaces.
        verify(contrast(Colors.focusRingStrong, Colors.background) >= Theme.contrastTextMinimum,
               "strong focus ring is below the text minimum on the background")
        verify(contrast(Colors.focusRingStrong, Colors.card) >= Theme.contrastTextMinimum,
               "strong focus ring is below the text minimum on the card surface")
        // Disabled text is exempt from WCAG, but must still be readable.
        verify(contrast(Colors.textDisabled, Colors.background) >= Theme.contrastUiMinimum,
               "disabled text is below the UI minimum on the background")
        verify(contrast(Colors.textDisabled, Colors.card) >= Theme.contrastUiMinimum,
               "disabled text is below the UI minimum on the card surface")
    }

    function test_semantic_status_contrast_contract() {
        const statuses = [Colors.success, Colors.warning, Colors.error, Colors.info]
        const surfaces = [Colors.background, Colors.card, Colors.secondary]
        for (let statusIndex = 0; statusIndex < statuses.length; ++statusIndex) {
            for (let surfaceIndex = 0; surfaceIndex < surfaces.length; ++surfaceIndex) {
                verify(contrast(statuses[statusIndex], surfaces[surfaceIndex]) >= Theme.contrastTextMinimum,
                       "semantic status contrast is below the text minimum: "
                       + statusIndex + "/" + surfaceIndex + ": "
                       + contrast(statuses[statusIndex], surfaces[surfaceIndex]))
            }
        }
        verify(contrast(Colors.destructiveForeground, Colors.destructive) >= Theme.contrastTextMinimum)
    }

    function test_chart_contrast_contract() {
        const charts = [Colors.chart1, Colors.chart2, Colors.chart3, Colors.chart4, Colors.chart5]
        const surfaces = [Colors.background, Colors.card, Colors.secondary]
        for (let chartIndex = 0; chartIndex < charts.length; ++chartIndex) {
            for (let surfaceIndex = 0; surfaceIndex < surfaces.length; ++surfaceIndex) {
                verify(contrast(charts[chartIndex], surfaces[surfaceIndex]) >= Theme.contrastUiMinimum,
                       "chart contrast is below the UI minimum: " + chartIndex + "/" + surfaceIndex)
            }
        }
    }

    function test_alpha_tokens_have_alpha() {
        const alphaNames = ["primaryMuted", "accentMuted", "destructiveMuted", "successMuted",
                            "warningMuted", "errorMuted", "infoMuted", "scrimSoft", "hoverOverlay",
                            "pressedOverlay", "selectedOverlay"]
        for (const name of alphaNames) {
            const value = Colors[name]
            verify(value !== undefined, "missing alpha token " + name)
            verify(value.a > 0 && value.a < 1, "token " + name + " alpha out of range: " + value.a)
        }
        compare(Colors.scrim.a >= Colors.scrimSoft.a, true)
    }

    function test_spacing_ladder() {
        const ladder = [Metrics.spacingNone, Metrics.spacing2xs, Metrics.spacingXs, Metrics.spacingSm,
                        Metrics.spacingMd, Metrics.spacingLg, Metrics.spacingXl, Metrics.spacing2xl,
                        Metrics.spacing3xl, Metrics.spacing4xl, Metrics.spacing5xl, Metrics.spacing6xl]
        for (let i = 1; i < ladder.length; ++i)
            verify(ladder[i] > ladder[i - 1], "spacing ladder not ascending at index " + i)
        compare(Metrics.spacingNone, 0)
    }

    function test_radius_ladder() {
        const ladder = [Metrics.radiusNone, Metrics.radiusXs, Metrics.radiusSm, Metrics.radiusMd,
                        Metrics.radiusBase, Metrics.radiusLg, Metrics.radiusXl]
        for (let i = 1; i < ladder.length; ++i)
            verify(ladder[i] >= ladder[i - 1], "radius ladder broken at index " + i)
        compare(Metrics.radiusPill, Metrics.radiusFull)
        compare(Metrics.inputRadius, Metrics.radiusField)
        compare(Metrics.radiusFull >= 999, true)
        // The field radius must stay between the base and the large radius.
        verify(Metrics.radiusField > Metrics.radiusBase, "field radius is not above the base radius")
        verify(Metrics.radiusField < Metrics.radiusLg, "field radius is not below the large radius")
    }

    function test_size_ladders() {
        verify(Metrics.iconXs < Metrics.iconSm && Metrics.iconSm < Metrics.iconMd
               && Metrics.iconMd < Metrics.iconLg && Metrics.iconLg < Metrics.iconXl)
        verify(Metrics.iconSizeXs === Metrics.iconXs)
        verify(Metrics.controlHeightXs < Metrics.controlHeightSm
               && Metrics.controlHeightSm < Metrics.controlHeightMd
               && Metrics.controlHeightMd < Metrics.controlHeightLg)
        compare(Metrics.controlHeight, Metrics.controlHeightMd)
        compare(Metrics.buttonHeight, Metrics.controlHeightMd)
        compare(Metrics.buttonHeightSm, Metrics.controlHeightSm)
        compare(Metrics.buttonHeightLg, Metrics.controlHeightLg)
        compare(Metrics.fieldHeight, Metrics.inputHeight)
        verify(Metrics.minimumTouchTarget >= 44)
        compare(Metrics.touchTargetMin, Metrics.minimumTouchTarget)
        compare(Metrics.keyboardFocusWidth, Metrics.focusRingWidth)
        compare(Metrics.keyboardFocusOffset, Metrics.focusRingOffset)
        verify(Metrics.scrollBarSize > 0 && Metrics.scrollBarMinSize >= Metrics.scrollBarSize)
    }

    function test_breakpoints() {
        verify(Metrics.mobileBreakpoint < Metrics.tabletBreakpoint)
        verify(Metrics.tabletBreakpoint < Metrics.desktopBreakpoint)
        verify(Metrics.desktopBreakpoint < Metrics.wideBreakpoint)
        compare(Metrics.breakpointMd, Metrics.mobileBreakpoint)
        compare(Metrics.breakpointLg, Metrics.tabletBreakpoint)
        compare(Metrics.breakpointXl, Metrics.desktopBreakpoint)
        compare(Metrics.breakpoint2xl, Metrics.wideBreakpoint)
        compare(Metrics.narrowBreakpoint, Metrics.mobileBreakpoint)
        verify(Metrics.mobileWindowMinWidth < Metrics.windowMinWidth)
        verify(Metrics.mobileWindowMinHeight < Metrics.windowMinHeight)
        verify(Metrics.windowMinWidth <= Metrics.windowWidth)
        verify(Metrics.windowMinHeight <= Metrics.windowHeight)
        verify(Metrics.contentWidthNarrow < Metrics.contentWidth
               && Metrics.contentWidth < Metrics.contentWidthWide
               && Metrics.contentWidthWide <= Metrics.contentMaxWidth)
        compare(Metrics.videoAspectRatio, 16.0 / 9.0)
    }

    function test_chrome_dimensions() {
        verify(Metrics.headerHeight > 0)
        verify(Metrics.sidebarWidth > Metrics.sidebarCollapsedWidth)
        verify(Metrics.drawerWidthWide > Metrics.drawerWidth)
        verify(Metrics.dialogWidthSmall < Metrics.dialogWidth && Metrics.dialogWidth < Metrics.dialogWidthLarge)
        verify(Metrics.toastWidth > 0 && Metrics.tooltipMaxWidth > 0)
        verify(Metrics.switchWidth > Metrics.switchHeight)
    }

    function test_font_scale() {
        const sizes = [Theme.fontSizeMicro, Theme.fontSizeCaption, Theme.fontSizeSmall,
                       Theme.fontSizeBody, Theme.fontSizeBodyLarge, Theme.fontSizeTitle,
                       Theme.fontSizeHeading, Theme.fontSizeHeadline, Theme.fontSizeDisplay,
                       Theme.fontSizeHero]
        for (let i = 1; i < sizes.length; ++i)
            verify(sizes[i] >= sizes[i - 1], "font size ladder broken at index " + i)
        verify(Theme.fontSizeHeroCompact < Theme.fontSizeHero)
        const pairs = [["fontHero", "fontSizeHero", "lineHeightHero"],
                       ["fontDisplay", "fontSizeDisplay", "lineHeightDisplay"],
                       ["fontHeadline", "fontSizeHeadline", "lineHeightHeadline"],
                       ["fontTitle", "fontSizeTitle", "lineHeightTitle"],
                       ["fontBody", "fontSizeBody", "lineHeightBody"],
                       ["fontSmall", "fontSizeSmall", "lineHeightSmall"],
                       ["fontMono", "fontSizeMono", "lineHeightMono"]]
        for (const [fontName, sizeName, lineName] of pairs) {
            compare(Theme[fontName].pixelSize, Theme[sizeName])
            verify(Theme[lineName] >= Theme[sizeName], lineName + " smaller than " + sizeName)
        }
    }

    function test_font_families_and_weights() {
        const bodyFonts = ["fontHero", "fontDisplay", "fontHeadline", "fontHeading", "fontTitle",
                           "fontBody", "fontBodyLarge", "fontStrong", "fontButton", "fontLabel",
                           "fontSmall", "fontCaption", "fontMicro"]
        for (const name of bodyFonts)
            compare(Theme[name].family, Theme.fontFamilyBody)
        const monoFonts = ["fontMono", "fontMonoLarge", "fontMonoSmall", "fontMonoTiny"]
        for (const name of monoFonts)
            compare(Theme[name].family, Theme.fontFamilyMono)
        verify(Theme.fontWeightRegular < Theme.fontWeightMedium)
        verify(Theme.fontWeightMedium < Theme.fontWeightSemibold)
        verify(Theme.fontWeightSemibold < Theme.fontWeightBold)
        compare(Theme.fontWeightNormal, Theme.fontWeightRegular)
        compare(Theme.fontButton.weight, Theme.fontWeightMedium)
    }

    function test_z_ladder() {
        const ladder = [Theme.zBase, Theme.zRaised, Theme.zSticky, Theme.zHeader, Theme.zSidebar,
                        Theme.zDrawer, Theme.zScrim, Theme.zPopover, Theme.zSheet, Theme.zDialog,
                        Theme.zToast, Theme.zTooltip, Theme.zLock]
        for (let i = 1; i < ladder.length; ++i)
            verify(ladder[i] > ladder[i - 1], "z ladder not ascending at index " + i)
        compare(Theme.zBase, 0)
        // Overlays must stay above the page chrome they cover.
        verify(Theme.zDrawer > Theme.zSidebar, "drawer must be above the sidebar")
        verify(Theme.zPopover > Theme.zHeader, "popover must be above the header")
        verify(Theme.zDialog > Theme.zPopover, "dialog must be above popovers")
        verify(Theme.zLock > Theme.zDialog, "lock layer must be above dialogs")
    }

    function test_opacity_tokens() {
        for (const name of ["disabledOpacity", "inactiveOpacity", "hoverOpacity", "pressedOpacity", "focusOpacity"]) {
            const value = Theme[name]
            verify(value > 0 && value <= 1, name + " out of range: " + value)
        }
        verify(Theme.hoverOpacity < Theme.pressedOpacity,
               "hover opacity must stay below the pressed opacity")
        verify(Theme.disabledOpacity < Theme.inactiveOpacity,
               "disabled opacity must stay below the inactive opacity")
    }
}
