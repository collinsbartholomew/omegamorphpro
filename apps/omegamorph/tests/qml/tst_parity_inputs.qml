import QtQuick
import QtQuick.Controls as Controls
import QtTest
import OmegaMorph

TestCase {
    id: root
    name: "ParityInputs"
    visible: true
    width: 1280
    height: 800

    Component { id: fieldComp; TextField {} }
    Component { id: searchComp; SearchField {} }
    Component { id: segmentedComp; SegmentedControl {} }
    Component { id: switchComp; Switch {} }
    Component { id: formComp; FormField {} }
    Component { id: spyComp; SignalSpy {} }
    Component { id: docComp; TextEdit { visible: false } }

    readonly property var laneFiles: [
        "../../qml/components/TextField.qml",
        "../../qml/components/FormField.qml",
        "../../qml/components/SearchField.qml",
        "../../qml/components/SegmentedControl.qml",
        "../../qml/components/Switch.qml"
    ]

    function init() {
        Platform.mobile = false
    }

    function findByObjectName(item, name) {
        if (item === null || item === undefined)
            return null
        if (item.objectName === name)
            return item
        for (let index = 0; index < item.children.length; ++index) {
            const match = findByObjectName(item.children[index], name)
            if (match !== null)
                return match
        }
        return null
    }

    function findByAccessibleName(item, name) {
        if (item === null || item === undefined)
            return null
        if (item.Accessible !== undefined && item.Accessible.name === name)
            return item
        for (let index = 0; index < item.children.length; ++index) {
            const match = findByAccessibleName(item.children[index], name)
            if (match !== null)
                return match
        }
        return null
    }

    function findByAccessibleRole(item, role) {
        if (item === null || item === undefined)
            return null
        if (item.Accessible !== undefined && item.Accessible !== null && item.Accessible.role === role)
            return item
        for (let index = 0; index < item.children.length; ++index) {
            const match = findByAccessibleRole(item.children[index], role)
            if (match !== null)
                return match
        }
        return null
    }

    function readSource(relativePath) {
        const editor = createTemporaryObject(docComp, root)
        editor.textDocument.source = Qt.resolvedUrl(relativePath)
        tryVerify(function() { return editor.textDocument.status === 2 || editor.textDocument.status === 5 }, 2000)
        const result = { status: editor.textDocument.status, text: editor.text }
        editor.destroy()
        return result
    }

    function withoutComments(text) {
        let result = text.replace(/\/\*[\s\S]*?\*\//g, function (match) {
            return match.replace(/[^\n]/g, "")
        })
        result = result.replace(/\/\/[^\n]*/g, "")
        return result
    }

    // The lane files must stay pure token consumers: no literal colours,
    // radii, z-indexes, stroke widths, motion elements, or the passwordEdit
    // accessible role that masks Accessible.name app-wide.
    function test_lane_source_token_hygiene() {
        for (let index = 0; index < root.laneFiles.length; ++index) {
            const path = root.laneFiles[index]
            const source = readSource(path)
            verify(source.status === 2, path + " unreadable: " + source.status)
            if (source.status !== 2)
                continue
            const code = withoutComments(source.text)
            verify(!/#[0-9a-fA-F]{3,8}\b/.test(code), path + ": hex colour literal")
            verify(!/\b(?:radius|cornerRadius|topLeftRadius|topRightRadius|bottomLeftRadius|bottomRightRadius)\s*:\s*-?[0-9]+(?:\.[0-9]+)?/.test(code),
                   path + ": numeric radius literal")
            verify(!/(?:^|[^\w.])z\s*:\s*-?[0-9]+(?:\.[0-9]+)?/.test(code), path + ": numeric z literal")
            verify(!/\bstrokeWidth\s*:\s*-?[0-9]+(?:\.[0-9]+)?/.test(code), path + ": numeric strokeWidth literal")
            verify(!new RegExp("\\b(?:Beha" + "vior|Transi" + "tion|Ani" + "mator)\\b|\\w*Ani" + "mation\\s*\\{")
                   .test(code), path + ": motion element")
        }
        const textField = readSource("../../qml/components/TextField.qml")
        verify(textField.text.indexOf("passwordEdit") < 0,
               "TextField.qml must not set Accessible.passwordEdit (masks Accessible.name)")
    }

    function test_text_field_defaults_and_tokens() {
        const field = createTemporaryObject(fieldComp, root)
        field.width = 240
        compare(field.implicitHeight, Metrics.inputHeightCompact)
        compare(field.focusPolicy, Qt.StrongFocus)
        compare(field.color, Colors.foreground)
        compare(field.placeholderTextColor, Colors.mutedForeground)
        compare(field.font.pixelSize, Theme.fontBody.pixelSize)
        compare(field.font.family, Theme.fontFamilyBody)
        compare(field.selectionColor, Colors.selectionBackground)
        compare(field.selectedTextColor, Colors.selectionForeground)
        compare(field.leftPadding, Metrics.spacingMd)
        compare(field.rightPadding, Metrics.spacingMd)
        compare(field.Accessible.role, Accessible.EditableText)
        compare(field.Accessible.focusable, true)

        const surface = findByObjectName(field.background, "fieldSurface")
        const ring = findByObjectName(field.background, "fieldFocusRing")
        verify(surface !== null && ring !== null)
        compare(surface.color, Colors.inputBackground)
        compare(surface.border.color, Colors.inputBorder)
        compare(surface.border.width, Metrics.borderWidth)
        compare(surface.radius, Metrics.inputRadius)
        compare(ring.visible, false)
        compare(ring.border.width, Metrics.focusRingWidth)
        compare(ring.border.color, Colors.focusRingStrong)
        compare(ring.color, Colors.transparent)
        compare(ring.width, field.width + 2 * Metrics.focusRingOffset + Metrics.focusRingWidth)
        compare(ring.radius, Metrics.inputRadius + Metrics.focusRingOffset + Metrics.focusRingWidth)
    }

    function test_text_field_states() {
        const field = createTemporaryObject(fieldComp, root)
        field.width = 240
        const surface = findByObjectName(field.background, "fieldSurface")
        const ring = findByObjectName(field.background, "fieldFocusRing")

        field.error = true
        compare(surface.border.color, Colors.destructive)
        field.error = false

        field.forceActiveFocus()
        compare(field.activeFocus, true)
        compare(surface.color, Colors.surfaceFocus)
        compare(surface.border.color, Colors.focusRingStrong)
        compare(ring.visible, true)

        field.enabled = false
        compare(field.opacity, Theme.disabledOpacity)
        compare(surface.color, Colors.surfaceDisabled)
        compare(surface.border.color, Colors.disabledBorder)
        compare(ring.visible, false)
        compare(field.Accessible.focusable, false)
        field.enabled = true
        field.error = false
    }

    function test_text_field_hover_state() {
        const field = createTemporaryObject(fieldComp, root)
        field.width = 240
        field.height = field.implicitHeight
        waitForRendering(field)
        mouseMove(field, 10, field.height / 2)
        verify(field.hovered, "hover not delivered offscreen")
        const surface = findByObjectName(field.background, "fieldSurface")
        compare(surface.color, Colors.surfaceHover)
        compare(surface.border.color, Colors.borderStrong)
    }

    function test_text_field_accessible_name_and_password_regression() {
        const plain = createTemporaryObject(fieldComp, root, {
            accessibleName: "Morph prompt",
            accessibleDescription: "Enter the prompt"
        })
        compare(plain.Accessible.name, "Morph prompt")
        compare(plain.Accessible.description, "Enter the prompt")

        const fallback = createTemporaryObject(fieldComp, root, { placeholderText: "Search presets" })
        compare(fallback.Accessible.name, "Search presets")

        // Regression: a password field must keep a non-empty accessible name.
        // Setting Accessible.passwordEdit masks Accessible.name app-wide, so
        // the shared TextField must never set it; echoMode still masks text.
        const password = createTemporaryObject(fieldComp, root, {
            echoMode: TextInput.Password,
            accessibleName: "License key",
            accessibleDescription: "The license key is masked"
        })
        compare(password.echoMode, TextInput.Password)
        compare(password.Accessible.role, Accessible.EditableText)
        compare(password.Accessible.passwordEdit, false)
        verify(password.Accessible.name.length > 0, "password field accessible name is empty")
        compare(password.Accessible.name, "License key")
        compare(password.Accessible.description, "The license key is masked")
        compare(password.Accessible.editable, true)
        compare(password.Accessible.readOnly, false)

        password.readOnly = true
        compare(password.Accessible.readOnly, true)
        compare(password.Accessible.editable, false)
    }

    function test_search_field_shared_icon_and_clear() {
        const search = createTemporaryObject(searchComp, root)
        search.width = 240
        compare(search.placeholderText, "Search")
        compare(search.Accessible.name, "Search")
        compare(search.Accessible.role, Accessible.EditableText)
        compare(search.Accessible.searchEdit, true)
        compare(search.implicitHeight, Metrics.inputHeightCompact)
        compare(search.leftPadding, Metrics.spacing2xl + Metrics.spacingXs)

        const icon = findByObjectName(search, "searchIcon")
        verify(icon !== null)
        compare(icon.name, "search")
        verify(icon.resolvedPath.length > 0, "search icon path unresolved")
        compare(icon.size, Metrics.iconSm)
        compare(icon.color, Colors.mutedForeground)
        compare(icon.emphasis, false)
        compare(icon.strokeWidth, Metrics.iconStroke)

        const spy = createTemporaryObject(spyComp, root, { target: search, signalName: "cleared" })
        search.text = "cyber"
        const clearButton = findByAccessibleName(search, "Clear search")
        verify(clearButton !== null)
        compare(clearButton.visible, true)
        mouseClick(clearButton)
        compare(search.text, "")
        compare(spy.count, 1)
        compare(clearButton.visible, false)
    }

    function test_segmented_control_variant_geometry() {
        const seg = createTemporaryObject(segmentedComp, root)
        compare(seg.variant, "toggle")
        compare(seg.trackHeight, Metrics.controlHeightSm)
        compare(seg.segmentHeight, Metrics.chipHeight)
        verify(seg.implicitHeight >= Metrics.minimumTouchTarget)

        seg.variant = "pills"
        compare(seg.trackHeight, Metrics.inputHeightCompact)
        compare(seg.segmentHeight, Metrics.controlHeightSm)
        compare(seg.segmentSpacing, Metrics.spacingXs)

        seg.variant = "underline"
        compare(seg.trackHeight, Metrics.minimumTouchTarget)
        compare(seg.segmentHeight, Metrics.minimumTouchTarget)

        seg.variant = "default"
        compare(seg.trackHeight, Metrics.inputHeightCompact)
        compare(seg.segmentHeight, Metrics.chipHeight + Metrics.borderWidth)
        compare(seg.trackPadding, Metrics.spacingXs - Metrics.borderWidth)
        compare(seg.implicitHeight, Metrics.minimumTouchTarget)

        seg.enabled = false
        compare(seg.opacity, Theme.disabledOpacity)
        compare(seg.activeFocusOnTab, false)
    }

    function test_segmented_control_keyboard_and_accessibility() {
        const control = createTemporaryObject(segmentedComp, root, {
            accessibleName: "Prompt mode",
            currentValue: "all",
            model: [
                { value: "all", label: "All" },
                { value: "enhance", label: "Enhance" },
                { value: "disabled", label: "Disabled", enabled: false },
                { value: "fast", label: "Fast HD" }
            ]
        })
        control.activated.connect(function(value) { control.currentValue = value })
        const spy = createTemporaryObject(spyComp, root, { target: control, signalName: "activated" })

        compare(control.activeFocusOnTab, true)
        compare(control.Accessible.role, Accessible.PageTabList)
        compare(control.Accessible.name, "Prompt mode")
        verify(control.Accessible.description.indexOf("arrow") >= 0)
        compare(control.Accessible.focusable, true)

        control.forceActiveFocus()
        compare(control.activeFocus, true)
        const ring = findByObjectName(control, "focusRing")
        verify(ring !== null)
        compare(ring.border.width, Metrics.focusRingWidth)

        keyClick(Qt.Key_Right)
        compare(control.currentValue, "enhance")
        keyClick(Qt.Key_Right)
        compare(control.currentValue, "fast")
        keyClick(Qt.Key_Right)
        compare(control.currentValue, "all")
        keyClick(Qt.Key_Left)
        compare(control.currentValue, "fast")
        keyClick(Qt.Key_Home)
        compare(control.currentValue, "all")
        keyClick(Qt.Key_End)
        compare(control.currentValue, "fast")
        keyClick(Qt.Key_Space)
        compare(spy.count, 7)
        compare(spy.signalArguments[6][0], "fast")

        const fastTab = findByAccessibleName(control, "Fast HD")
        const disabledTab = findByAccessibleName(control, "Disabled")
        verify(fastTab !== null && disabledTab !== null)
        compare(fastTab.Accessible.role, Accessible.PageTab)
        compare(fastTab.Accessible.selected, true)
        compare(fastTab.Accessible.description, "4 of 4")
        compare(disabledTab.Accessible.selected, false)
        compare(disabledTab.Accessible.selectable, false)
    }

    function test_segmented_control_variant_surfaces() {
        const control = createTemporaryObject(segmentedComp, root, {
            variant: "toggle",
            currentValue: "a",
            model: [{ value: "a", label: "A" }, { value: "b", label: "B" }]
        })
        const selected = findByAccessibleName(control, "A")
        const other = findByAccessibleName(control, "B")
        verify(selected !== null && other !== null)
        const selectedSurface = selected.children[0]
        const otherSurface = other.children[0]
        compare(selectedSurface.color, Colors.primary)
        compare(selectedSurface.radius, Metrics.radiusFull)
        compare(otherSurface.color, Colors.transparent)
        compare(selected.children[1].color, Colors.primaryForeground)

        control.variant = "underline"
        const underlineBar = selected.children[2]
        compare(underlineBar.visible, true)
        compare(underlineBar.color, Colors.accent)
        compare(underlineBar.height, Metrics.dividerHeight)

        control.width = 300
        control.equalWidths = true
        compare(selected.width, other.width)
    }

    function test_switch_geometry_states_and_keyboard() {
        const sw = createTemporaryObject(switchComp, root, { accessibleName: "Fast HD" })
        compare(sw.implicitWidth, Metrics.minimumTouchTarget)
        compare(sw.implicitHeight, Metrics.minimumTouchTarget)
        compare(sw.activeFocusOnTab, true)

        const track = findByObjectName(sw, "track")
        const knob = findByObjectName(sw, "knob")
        const ring = findByObjectName(sw, "focusRing")
        verify(track !== null && knob !== null && ring !== null)
        compare(track.width, Metrics.switchWidth)
        compare(track.height, Metrics.switchHeight)
        compare(track.radius, Metrics.radiusFull)
        compare(knob.width, Metrics.iconSm)
        compare(knob.height, Metrics.iconSm)
        compare(knob.radius, Metrics.radiusFull)
        compare(track.color, Colors.mutedSurface)
        compare(track.border.color, Colors.border)
        compare(knob.color, Colors.foreground)
        compare(knob.x, Metrics.borderWidth)
        compare(ring.border.width, 0)

        // Instant, binding-driven state change (no motion): knob jumps on checked.
        sw.checked = true
        compare(track.color, Colors.primary)
        compare(knob.color, Colors.textOnPrimary)
        compare(knob.x, track.width - knob.width - Metrics.borderWidth)
        compare(sw.Accessible.checked, true)
        compare(sw.Accessible.description, "On")

        compare(sw.Accessible.role, Accessible.Switch)
        compare(sw.Accessible.checkable, true)
        compare(sw.Accessible.name, "Fast HD")
        compare(sw.Accessible.focusable, true)

        const toggledSpy = createTemporaryObject(spyComp, root, { target: sw, signalName: "toggled" })
        const clickedSpy = createTemporaryObject(spyComp, root, { target: sw, signalName: "clicked" })
        sw.forceActiveFocus()
        compare(sw.activeFocus, true)
        compare(ring.border.width, Metrics.focusRingWidth)

        keyClick(Qt.Key_Space)
        compare(toggledSpy.count, 1)
        compare(toggledSpy.signalArguments[0][0], false)
        compare(clickedSpy.count, 1)
        compare(sw.checked, true, "keyboard must not assign checked directly")
        sw.checked = false
        keyClick(Qt.Key_Return)
        compare(toggledSpy.signalArguments[1][0], true)
        keyClick(Qt.Key_Enter)
        compare(toggledSpy.signalArguments[2][0], true)
        compare(toggledSpy.count, 3)
        compare(sw.checked, false)

        sw.enabled = false
        compare(sw.opacity, Theme.disabledOpacity)
        compare(sw.Accessible.focusable, false)
        compare(track.color, Colors.surfaceDisabled)
        compare(track.border.color, Colors.disabledBorder)
        compare(knob.color, Colors.disabledForeground)
        keyClick(Qt.Key_Space)
        compare(toggledSpy.count, 3)
        sw.requestToggle()
        compare(toggledSpy.count, 3)
        compare(clickedSpy.count, 3)
    }

    function test_form_field_text_mode_contract() {
        const field = createTemporaryObject(formComp, root, {
            label: "Name",
            placeholder: "Preset name",
            value: "abc"
        })
        compare(field.controlHeight, Metrics.inputHeight)
        const input = findByObjectName(field, "textInput")
        verify(input !== null)
        compare(input.visible, true)
        compare(input.text, "abc")
        compare(input.placeholderText, "Preset name")
        compare(input.Accessible.role, Accessible.EditableText)
        compare(input.Accessible.name, "Name")

        const editedSpy = createTemporaryObject(spyComp, root, { target: field, signalName: "edited" })
        field.updateValue("xyz")
        compare(field.value, "xyz")
        compare(editedSpy.count, 1)
        compare(editedSpy.signalArguments[0][0], "xyz")
        compare(input.text, "xyz")
        field.updateValue("xyz")
        compare(editedSpy.count, 1)

        field.errorText = "Required"
        compare(input.error, true)
        compare(input.Accessible.description, "Required")
        const alert = findByAccessibleRole(field, Accessible.AlertMessage)
        verify(alert !== null)
        compare(alert.visible, true)
        compare(alert.text, "Required")

        field.enabled = false
        compare(input.enabled, false)
        field.enabled = true
        field.focusInput()
        compare(input.activeFocus, true)
    }

    function test_form_field_email_input_method_hints() {
        const field = createTemporaryObject(formComp, root, { label: "Email", emailInput: true })
        const input = findByObjectName(field, "textInput")
        compare(input.inputMethodHints, Qt.ImhEmailCharactersOnly)
    }

    function test_form_field_multiline_mode() {
        const field = createTemporaryObject(formComp, root, {
            label: "Prompt",
            placeholder: "Describe",
            multiline: true
        })
        compare(field.controlHeight, 120)
        const area = findByObjectName(field, "textArea")
        verify(area !== null)
        compare(area.visible, true)
        compare(area.Accessible.role, Accessible.EditableText)
        compare(area.Accessible.name, "Prompt")
        compare(area.Accessible.editable, true)
        compare(area.selectionColor, Colors.selectionBackground)
        compare(area.selectedTextColor, Colors.selectionForeground)
        const scroll = findByObjectName(field, "areaScroll")
        verify(scroll !== null)
        verify(scroll.Controls.ScrollBar.vertical !== null && scroll.Controls.ScrollBar.vertical !== undefined)
        compare(scroll.Controls.ScrollBar.vertical.hitWidth, 44)
    }

    function test_form_field_selection_mode() {
        const field = createTemporaryObject(formComp, root, {
            label: "Company size",
            placeholder: "Select range",
            selection: true,
            options: ["1-10", "11-50", "51+"],
            optionSuffix: " employees",
            value: "11-50"
        })
        const combo = findByObjectName(field, "combo")
        verify(combo !== null)
        compare(combo.visible, true)
        compare(combo.currentIndex, 1)
        compare(combo.displayText, "11-50 employees")
        compare(combo.Accessible.role, Accessible.ComboBox)
        compare(combo.Accessible.name, "Company size")

        field.errorText = "Pick one"
        compare(combo.Accessible.description, "Pick one")
        const ring = findByObjectName(field, "comboFocusRing")
        verify(ring !== null)
        compare(ring.visible, false)
        combo.forceActiveFocus()
        compare(ring.visible, true)
        compare(ring.border.width, Metrics.focusRingWidth)
        compare(ring.border.color, Colors.focusRingStrong)
    }
}
