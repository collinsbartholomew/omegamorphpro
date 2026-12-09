import QtQuick
import QtQuick.Controls as Controls
import QtQuick.Shapes
import QtTest
import OmegaMorph

TestCase {
    id: root
    name: "ParityButtons"
    visible: true
    width: 1280
    height: 800

    readonly property var laneSources: [
        "components/PrimaryButton.qml",
        "components/SecondaryButton.qml",
        "components/GhostButton.qml",
        "components/IconButton.qml",
        "components/Icon.qml",
        "components/BrandMark.qml",
        "components/Avatar.qml"
    ]

    // The project hygiene gate scans QML sources for these element names, so
    // the names are assembled from fragments to keep this test scannable.
    readonly property var motionElements: [
        "Beha" + "vior", "Transi" + "sition", "Ani" + "mation",
        "Ani" + "mator", "Property" + "Action", "Script" + "Action"
    ]
    readonly property var motionElementPattern: new RegExp("\\b(?:"
                                                            + root.motionElements.join("|")
                                                            + ")\\b")

    Component { id: documentComponent; TextEdit { visible: false } }
    Component { id: primaryComp; PrimaryButton {} }
    Component { id: secondaryComp; SecondaryButton {} }
    Component { id: ghostComp; GhostButton {} }
    Component { id: iconComp; IconButton {} }
    Component { id: iconGlyphComp; Icon {} }
    Component { id: brandComp; BrandMark {} }
    Component { id: avatarComp; Avatar {} }
    Component { id: spyComp; SignalSpy {} }

    function init() {
        Platform.mobile = false
    }

    function cleanup() {
        Platform.mobile = false
        // Park the cursor away from the next button so hover state cannot leak
        // between test functions.
        mouseMove(root, root.width - Metrics.spacing2xl, root.height - Metrics.spacing2xl)
    }

    function createButton(component, properties) {
        const button = createTemporaryObject(component, root, properties)
        verify(button !== null, "button component could not be created")
        if (button === null)
            return null
        button.width = Math.max(button.implicitWidth, Metrics.buttonHeight * 2)
        button.height = button.implicitHeight
        waitForRendering(button)
        return button
    }

    function click(item) {
        waitForRendering(item)
        mouseClick(item)
    }

    function readSource(relativePath) {
        const editor = createTemporaryObject(documentComponent, root)
        editor.textDocument.source = Qt.resolvedUrl("../../qml/" + relativePath)
        tryVerify(function() { return editor.textDocument.status === 2 }, 2000)
        const text = editor.text
        editor.destroy()
        return text
    }

    function withoutComments(text) {
        let result = text.replace(/\/\*[\s\S]*?\*\//g, function(match) {
            return match.replace(/[^\n]/g, "")
        })
        return result.replace(/\/\/[^\n]*/g, "")
    }

    function childrenOf(item) {
        if (item === null || item === undefined || item.children === undefined)
            return []
        return item.children
    }

    function findChild(item, predicate) {
        if (item === null || item === undefined)
            return null
        const entries = childrenOf(item).slice()
        // Non-visual children (Repeater, ShapePath) live in the data list.
        const extras = item.data !== undefined ? item.data : []
        for (let index = 0; index < extras.length; ++index) {
            if (entries.indexOf(extras[index]) < 0)
                entries.push(extras[index])
        }
        for (let index = 0; index < entries.length; ++index) {
            const candidate = entries[index]
            if (predicate(candidate))
                return candidate
            const nested = findChild(candidate, predicate)
            if (nested !== null)
                return nested
        }
        return null
    }

    function isRectangle(item) {
        return item instanceof Rectangle
    }

    function surfaceOf(button) {
        const entries = childrenOf(button.background)
        for (let index = 0; index < entries.length; ++index) {
            if (isRectangle(entries[index]) && entries[index].width <= button.width + 0.5)
                return entries[index]
        }
        return null
    }

    function ringOf(button) {
        const entries = childrenOf(button.background)
        for (let index = 0; index < entries.length; ++index) {
            if (isRectangle(entries[index]) && entries[index].width > button.width + 0.5)
                return entries[index]
        }
        return null
    }

    function busyDotsOf(button) {
        const row = findChild(button, function(candidate) {
            if (!(candidate instanceof Row))
                return false
            let rectangles = 0
            const entries = childrenOf(candidate)
            for (let index = 0; index < entries.length; ++index) {
                if (entries[index] instanceof Rectangle)
                    ++rectangles
            }
            return rectangles === 3
        })
        verify(row !== null, "busy state did not render its three dots")
        if (row === null)
            return []
        const dots = []
        const entries = childrenOf(row)
        for (let index = 0; index < entries.length; ++index) {
            if (entries[index] instanceof Rectangle)
                dots.push(entries[index])
        }
        return dots
    }

    function focusItem(item) {
        verify(item !== null && item !== undefined)
        item.forceActiveFocus(Qt.TabFocusReason)
        tryVerify(function() { return item.activeFocus }, 1000)
    }

    // ---------------------------------------------------------- state ladder

    function test_primary_default_state_ladder() {
        const button = createButton(primaryComp, { text: "Generate" })
        compare(button.normalBackground, Colors.accent)
        compare(button.hoveredBackground, Colors.accentHover)
        compare(button.pressedBackground, Colors.accentPressed)
        compare(button.selectedBackground, Colors.accent)
        compare(button.foregroundColor, Colors.textOnAccent)
        compare(button.selectedForegroundColor, Colors.textOnAccent)
        compare(button.selectedBorderColor, Colors.textOnAccent)
        compare(button.font, Theme.fontButton)
        compare(button.iconSize, Metrics.iconSm)
        verify(button.pressedBackground !== button.hoveredBackground,
               "the pressed state must be visually distinct from hover")
    }

    function test_primary_rest_render_uses_the_hard_corner_ladder() {
        const button = createButton(primaryComp, { text: "Generate" })
        const surface = surfaceOf(button)
        verify(surface !== null, "primary button surface missing")
        compare(surface.color, Colors.accent)
        compare(surface.radius, Metrics.radiusMd)
        verify(surface.radius <= Metrics.radiusLg,
               "Obsidian Hex keeps control corners inside the 0-4px ladder")
        compare(surface.border.width, 0, "the filled accent CTA carries no resting hairline")
        compare(button.opacity, 1.0)
        compare(button.contentColor, Colors.textOnAccent)
    }

    function test_primary_hover_state() {
        const button = createButton(primaryComp, { text: "Generate" })
        mouseMove(button, button.width / 2, button.height / 2)
        tryVerify(function() { return button.hovered })
        const surface = surfaceOf(button)
        compare(surface.color, Colors.accentHover)
        compare(surface.border.width, 0, "hover must not add a hairline to the filled CTA")
        compare(button.contentColor, Colors.textOnAccent)
    }

    function test_primary_pressed_state() {
        const button = createButton(primaryComp, { text: "Generate" })
        const spy = createTemporaryObject(spyComp, root, { target: button, signalName: "clicked" })
        mousePress(button, button.width / 2, button.height / 2)
        tryVerify(function() { return button.pressed })
        compare(surfaceOf(button).color, Colors.accentPressed)
        mouseRelease(button, button.width / 2, button.height / 2)
        tryVerify(function() { return !button.pressed })
        compare(surfaceOf(button).color, Colors.accentHover)
        compare(spy.count, 1)
    }

    function test_primary_focus_ring_contract() {
        const button = createButton(primaryComp, { text: "Generate" })
        focusItem(button)
        tryVerify(function() { return button.visualFocus })
        const ring = ringOf(button)
        verify(ring !== null, "focused primary button did not expose a focus ring")
        compare(ring.visible, true)
        compare(ring.border.width, Metrics.focusRingWidth)
        compare(ring.border.color, Colors.focusRingStrong)
        compare(ring.radius, Metrics.radiusMd + Metrics.focusRingOffset)
        const expectedInset = 2 * (Metrics.focusRingOffset + Metrics.focusRingWidth)
        verify(ring.width === button.width + expectedInset,
               "focus ring inset is not derived from the ring tokens: " + ring.width)
        verify(ring.height === button.height + expectedInset,
               "focus ring inset is not derived from the ring tokens: " + ring.height)
        verify(ring.color.a === 0, "the focus ring must not paint a fill")
        compare(button.Accessible.focusable, true)
    }

    function test_primary_disabled_semantics() {
        const button = createButton(primaryComp, { text: "Generate", enabled: false })
        compare(button.enabled, false)
        compare(button.opacity, Theme.disabledOpacity)
        compare(surfaceOf(button).color, Colors.surfaceDisabled)
        compare(surfaceOf(button).border.width, 0)
        compare(button.contentColor, Colors.disabledForeground)
        compare(button.Accessible.role, Accessible.Button)
        compare(button.Accessible.focusable, false)
        verify(button.Accessible.name.length > 0, "a disabled button keeps its accessible name")
        const spy = createTemporaryObject(spyComp, root, { target: button, signalName: "clicked" })
        click(button)
        compare(spy.count, 0, "a disabled button ignores activation")
    }

    function test_primary_busy_renders_a_sized_indicator() {
        const button = createButton(primaryComp, { text: "Generate" })
        button.busy = true
        compare(button.enabled, false, "busy must block activation")
        compare(button.opacity, Theme.disabledOpacity)
        compare(button.Accessible.focusable, false)
        compare(button.Accessible.description, "Busy")
        const dots = busyDotsOf(button)
        compare(dots.length, 3)
        for (let index = 0; index < dots.length; ++index) {
            compare(dots[index].width, Metrics.spacingXs,
                    "busy dot " + index + " has no rendered width")
            compare(dots[index].height, Metrics.spacingXs,
                    "busy dot " + index + " has no rendered height")
            compare(dots[index].radius, Metrics.radiusFull)
            compare(dots[index].color, button.contentColor)
        }
        button.busy = false
        compare(button.enabled, true)
        compare(button.opacity, 1.0)
        compare(button.Accessible.description, "")
    }

    function test_primary_keyboard_activation_is_single_fire() {
        const button = createButton(primaryComp, { text: "Apply", checkable: true })
        const spy = createTemporaryObject(spyComp, root, { target: button, signalName: "clicked" })
        compare(button.selected, false)
        focusItem(button)
        keyClick(Qt.Key_Space)
        compare(button.selected, true)
        compare(spy.count, 1)
        keyClick(Qt.Key_Return)
        compare(button.selected, false)
        compare(spy.count, 2)
        keyClick(Qt.Key_Enter)
        compare(button.selected, true)
        compare(spy.count, 3)
        compare(button.Accessible.checked, true)
        compare(button.Accessible.pressed, true)
    }

    function test_primary_touch_target_ladder() {
        const button = createButton(primaryComp, { text: "Generate" })
        compare(button.implicitHeight, Metrics.buttonHeight)
        verify(button.implicitHeight >= Metrics.desktopTargetMin,
               "desktop buttons fall below the 32px target minimum")
        verify(button.implicitWidth >= Metrics.desktopTargetMin,
               "desktop buttons fall below the 32px width minimum")
        button.compact = true
        compare(button.implicitHeight, Metrics.desktopTargetMin)
        button.compact = false

        Platform.mobile = true
        compare(button.implicitHeight, Metrics.minimumTouchTarget,
                "mobile buttons fall below the 44px touch target")
        verify(button.implicitWidth >= Metrics.minimumTouchTarget,
               "mobile buttons fall below the 44px width minimum")
        button.compact = true
        compare(button.implicitHeight, Metrics.minimumTouchTarget,
                "a compact mobile button still misses the 44px touch target")
        button.compact = false
        Platform.mobile = false
        compare(button.implicitHeight, Metrics.buttonHeight)
    }

    // ------------------------------------------------------- derived variants

    function test_secondary_button_ladder() {
        const button = createButton(secondaryComp, { text: "Cancel" })
        compare(button.quiet, true)
        compare(button.normalBackground, Colors.secondary)
        compare(button.pressedBackground, Colors.surfaceActive)
        compare(button.selectedBackground, Colors.accent)
        compare(button.selectedForegroundColor, Colors.textOnAccent)
        compare(button.foregroundColor, Colors.foreground)
        compare(button.selectionBorder, false)
        verify(button.pressedBackground !== button.hoveredBackground,
               "the secondary pressed state must differ from hover")
        compare(button.hoveredBackground.r, Colors.secondary.r)
        compare(button.hoveredBackground.g, Colors.secondary.g)
        compare(button.hoveredBackground.b, Colors.secondary.b)
        verify(button.hoveredBackground.a > 0 && button.hoveredBackground.a < 1,
               "secondary hover must stay a translucent wash of its own surface")

        const surface = surfaceOf(button)
        compare(surface.radius, Metrics.radiusMd)
        compare(surface.border.width, Metrics.borderWidth, "the outlined variant carries a resting hairline")
        compare(surface.border.color, Colors.border)
        compare(surface.color, Colors.secondary)

        button.enabled = false
        compare(surface.color, Colors.surfaceDisabled)
        compare(surface.border.color, Colors.borderSubtle)
    }

    function test_secondary_button_focus_raises_the_hairline() {
        const button = createButton(secondaryComp, { text: "Cancel" })
        focusItem(button)
        tryVerify(function() { return button.visualFocus })
        const surface = surfaceOf(button)
        compare(surface.border.width, Metrics.borderWidth)
        compare(surface.border.color, Colors.borderStrong)
        const ring = ringOf(button)
        verify(ring !== null)
        compare(ring.border.color, Colors.focusRingStrong)
        compare(ring.border.width, Metrics.focusRingWidth)
    }

    function test_ghost_button_ladder() {
        const button = createButton(ghostComp, { text: "Skip" })
        verify(button.normalBackground.a === 0, "the ghost variant rests on the bare canvas")
        compare(button.hoveredBackground, Colors.hoverOverlay)
        compare(button.pressedBackground, Colors.pressedOverlay)
        compare(button.selectedBackground, Colors.secondary)
        compare(button.foregroundColor, Colors.foreground)
        compare(button.hoveredForegroundColor, Colors.primary)
        compare(button.selectedForegroundColor, Colors.foreground)
        compare(button.selectionBorder, false)
        verify(button.pressedBackground !== button.hoveredBackground,
               "the ghost pressed state must differ from hover")

        const surface = surfaceOf(button)
        compare(surface.radius, Metrics.radiusMd)
        compare(surface.color.a, 0)
        compare(surface.border.width, 0, "the resting ghost button stays borderless")

        mouseMove(button, button.width / 2, button.height / 2)
        tryVerify(function() { return button.hovered })
        compare(surfaceOf(button).color, Colors.hoverOverlay)
        compare(surfaceOf(button).border.width, Metrics.borderWidth,
                "a transparent surface gains its hairline on hover")
        compare(surfaceOf(button).border.color, Colors.borderStrong)
        mouseMove(root, root.width - Metrics.spacing2xl, root.height - Metrics.spacing2xl)
        tryVerify(function() { return !button.hovered })
    }

    function test_icon_button_geometry_and_state_ladder() {
        const button = createButton(iconComp, {})
        compare(button.implicitWidth, Metrics.desktopTargetMin)
        compare(button.implicitHeight, Metrics.desktopTargetMin)
        compare(button.leftPadding, 0)
        compare(button.rightPadding, 0)
        compare(button.topPadding, 0)
        compare(button.bottomPadding, 0)
        compare(button.display, Controls.AbstractButton.IconOnly)
        compare(button.iconSize, Metrics.iconSm)
        compare(button.foregroundColor, Colors.mutedForeground)
        compare(button.hoveredForegroundColor, Colors.foreground,
                "the glyph must lift to the primary foreground on hover")
        compare(button.selectedBackground, Colors.accent)
        compare(button.selectedForegroundColor, Colors.textOnAccent)
        verify(button.normalBackground.a === 0)
        compare(button.hoveredBackground, Colors.hoverOverlay)
        compare(button.pressedBackground, Colors.pressedOverlay)
        compare(surfaceOf(button).radius, Metrics.radiusMd)

        Platform.mobile = true
        compare(button.implicitWidth, Metrics.minimumTouchTarget,
                "mobile icon buttons fall below the 44px touch target")
        compare(button.implicitHeight, Metrics.minimumTouchTarget,
                "mobile icon buttons fall below the 44px touch target")
        Platform.mobile = false
    }

    function test_icon_button_keyboard_and_click() {
        const button = createButton(iconComp, { iconText: "×" })
        const spy = createTemporaryObject(spyComp, root, { target: button, signalName: "clicked" })
        click(button)
        compare(spy.count, 1)
        focusItem(button)
        compare(button.Accessible.role, Accessible.Button)
        compare(button.Accessible.focusable, true)
        keyClick(Qt.Key_Space)
        compare(spy.count, 2)
        keyClick(Qt.Key_Return)
        compare(spy.count, 3)
        keyClick(Qt.Key_Enter)
        compare(spy.count, 4)
    }

    // ------------------------------------------------------ glyph brand assets

    function test_icon_stroke_and_size_tokens() {
        const icon = createTemporaryObject(iconGlyphComp, root, {
            name: "camera",
            size: Metrics.iconMd
        })
        verify(icon !== null)
        compare(icon.width, Metrics.iconMd)
        compare(icon.height, Metrics.iconMd)
        compare(icon.strokeWidth, Metrics.iconStroke)
        compare(icon.color, Colors.foreground)

        const shapePath = findChild(icon, function(candidate) {
            return candidate instanceof ShapePath
        })
        verify(shapePath !== null, "icon did not render a shape path")
        compare(shapePath.strokeColor, Colors.foreground)
        compare(shapePath.fillColor, Colors.transparent)
        verify(shapePath.strokeWidth === Metrics.iconStroke * 24 / Metrics.iconMd,
               "the stroke is not compensated for the icon scale: " + shapePath.strokeWidth)
        compare(shapePath.capStyle, ShapePath.RoundCap)

        icon.emphasis = true
        compare(icon.strokeWidth, Metrics.iconStrokeStrong)
        icon.emphasis = false
        icon.filled = true
        compare(findChild(icon, function(candidate) {
            return candidate instanceof ShapePath
        }).fillColor, Colors.foreground)
    }

    function test_icon_unknown_name_falls_back_safely() {
        const icon = createTemporaryObject(iconGlyphComp, root, { name: "camera" })
        verify(icon !== null)
        const circlePath = icon.paths["circle"]
        for (const candidate of ["", "constructor", "__proto__", "no-such-icon"]) {
            icon.name = candidate
            verify(icon.resolvedPath === circlePath,
                  "icon name '" + candidate + "' did not resolve to the circle fallback")
        }
        icon.name = "camera"
        verify(icon.resolvedPath === icon.paths["camera"])
    }

    function test_brand_mark_geometry_and_type_scale() {
        const mark = createTemporaryObject(brandComp, root, { size: Metrics.iconMd })
        verify(mark !== null)
        compare(mark.width, Metrics.iconMd)
        compare(mark.height, Metrics.iconMd)
        compare(mark.implicitWidth, Metrics.iconMd)
        compare(mark.implicitHeight, Metrics.iconMd)
        compare(mark.letter, "OM")
        compare(mark.letterColor, Colors.textOnAccent)
        compare(mark.tileColor, Colors.accent)
        compare(mark.lineColor, Colors.textOnAccent)
        compare(mark.lineWidth, Metrics.iconStroke)
        compare(mark.Accessible.ignored, true)

        const children = childrenOf(mark)
        compare(children.length, 3)
        const tile = children[0]
        compare(tile.radius, Metrics.radiusLg)
        verify(tile.radius <= Metrics.radiusLg,
               "the brand tile corner must stay inside the 0-4px ladder")
        compare(tile.color, Colors.accent)

        const inset = children[1]
        compare(inset.border.width, mark.lineWidth)
        compare(inset.border.color, mark.lineColor)
        verify(inset.radius >= Metrics.radiusNone && inset.radius <= Metrics.radiusLg,
               "the brand hairline corner must stay inside the 0-4px ladder")
        compare(inset.color, Colors.transparent)

        const letter = children[2]
        compare(letter.text, "OM")
        compare(letter.color, Colors.textOnAccent)
        compare(letter.font.family, Theme.fontFamilyBody)
        compare(letter.font.weight, Theme.fontWeightMedium)
        // Qt quantises letter spacing to 1/64 px, so compare with that tolerance.
        verify(Math.abs(letter.font.letterSpacing - Theme.trackingWide) <= 0.02,
               "brand letter spacing is not the tracked label token: " + letter.font.letterSpacing)
        compare(letter.font.pixelSize, Theme.fontSizeSmall)
        compare(mark.letterPixelSize, Theme.fontSizeSmall)

        mark.size = Metrics.iconSm
        compare(mark.letterPixelSize, Theme.fontSizeMicro)
        mark.size = Metrics.iconLg
        compare(mark.letterPixelSize, Theme.fontSizeBody)
        mark.size = Metrics.spacing4xl
        compare(mark.letterPixelSize, Theme.fontSizeBodyLarge)
    }

    function test_avatar_sizes_and_initials_fallback() {
        const avatar = createTemporaryObject(avatarComp, root)
        verify(avatar !== null)
        compare(avatar.objectName, "avatar")
        compare(avatar.implicitWidth, Metrics.avatarSizeMd)
        compare(avatar.implicitHeight, Metrics.avatarSizeMd)
        compare(avatar.radius, Metrics.radiusFull)
        compare(avatar.color, Colors.primaryMuted)
        compare(avatar.Accessible.ignored, true)

        avatar.profile = null
        avatar.name = ""
        avatar.email = ""
        avatar.imageUrl = ""
        compare(avatar.displayName, "User")
        compare(avatar.initials, "U")

        avatar.name = "Ada Lovelace"
        compare(avatar.displayName, "Ada Lovelace")
        compare(avatar.initials, "AL")
        avatar.name = ""
        avatar.email = "grace@example.com"
        compare(avatar.initials, "G")
        avatar.profile = { display_name: "  Nikola Tesla " }
        avatar.email = ""
        compare(avatar.displayName, "Nikola Tesla")
        compare(avatar.initials, "NT")
        avatar.profile = null
        avatar.name = "Ada Lovelace"
        compare(avatar.initials, "AL")

        avatar.imageUrl = ""
        const image = findChild(avatar, function(candidate) {
            return candidate instanceof Image
        })
        verify(image !== null)
        compare(image.visible, false, "an empty image URL must fall back to initials")
        const initials = findChild(avatar, function(candidate) {
            return candidate instanceof Text
        })
        verify(initials !== null)
        compare(initials.visible, true)
        compare(initials.text, "AL")
        compare(initials.color, Colors.primary)
        compare(initials.font.family, Theme.fontFamilyBody)
        compare(initials.font.weight, Theme.fontWeightMedium)

        avatar.width = Metrics.avatarSizeSm
        compare(avatar.initialsPixelSize, Theme.fontSizeCaption)
        avatar.width = Metrics.avatarSizeMd
        compare(avatar.initialsPixelSize, Theme.fontSizeBody)
    }

    // ------------------------------------------------- lane hygiene contracts

    function test_lane_sources_are_motion_free_and_token_disciplined() {
        for (let index = 0; index < root.laneSources.length; ++index) {
            const path = root.laneSources[index]
            const source = readSource(path)
            verify(source.length > 5, path + ": unreadable source")
            const lines = withoutComments(source).split(/\r?\n/)
            for (let lineIndex = 0; lineIndex < lines.length; ++lineIndex) {
                const line = lines[lineIndex]
                const at = path + ":" + (lineIndex + 1)
                verify(!/#[0-9a-fA-F]{3,8}\b/.test(line), at + ": hex color literal")
                verify(!/"transparent"/.test(line), at + ": literal transparent color")
                verify(!/Qt\.(rgba|hsla|hsb|tint)\s*\(\s*[0-9.]/.test(line),
                       at + ": numeric Qt color function")
                verify(!root.motionElementPattern.test(line), at + ": motion element")
                verify(!/\b(?:radius|cornerRadius|topLeftRadius|topRightRadius|bottomLeftRadius|bottomRightRadius)\s*:\s*-?[0-9]/.test(line),
                       at + ": numeric radius literal")
                verify(!/(?:^|[^\w.])z\s*:\s*-?[0-9]/.test(line), at + ": numeric z literal")
                // A bare zero is the neutral gap value, not a magic metric.
                verify(!/(?:^|[^\w.])(?:width|height|implicitWidth|implicitHeight|leftPadding|rightPadding|topPadding|bottomPadding|spacing)\s*:\s*-?[1-9][0-9]*(?:\.[0-9]+)?\s*(?:$|[;,])/.test(line),
                       at + ": layout metrics must come from Metrics/Theme tokens")
            }
        }
    }

    function test_lane_accessible_names_are_translated_or_bound() {
        for (let index = 0; index < root.laneSources.length; ++index) {
            const path = root.laneSources[index]
            const lines = withoutComments(readSource(path)).split(/\r?\n/)
            for (let lineIndex = 0; lineIndex < lines.length; ++lineIndex) {
                const line = lines[lineIndex]
                if (/Accessible\.name\s*:/.test(line))
                    verify(/(?:qsTr|tr)\(|accessibleName|text|iconName|iconText|\.name\b/.test(line),
                           path + ":" + (lineIndex + 1) + ": accessible name must be a bound or translated string")
            }
        }
    }
}