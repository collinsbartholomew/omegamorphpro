import QtQuick
import QtTest
import QtQuick.Controls as Controls
import OmegaMorph

TestCase {
    id: root
    name: "Buttons"
    visible: true

    function click(item) {
        waitForRendering(item)
        mouseClick(item)
    }

    function focusRing(button) {
        const entries = button.background !== undefined && button.background !== null
                      ? button.background.children : []
        for (let index = 0; index < entries.length; ++index) {
            const candidate = entries[index]
            if (candidate instanceof Rectangle && candidate.visible && candidate.border.width > 1)
                return candidate
        }
        return null
    }

    Component { id: primaryComp; PrimaryButton {} }
    Component { id: secondaryComp; SecondaryButton {} }
    Component { id: ghostComp; GhostButton {} }
    Component { id: iconComp; IconButton {} }

    function test_primary_defaults() {
        const btn = createTemporaryObject(primaryComp, root)
        compare(btn.implicitHeight, Metrics.buttonHeight)
        compare(btn.compact, false)
        compare(btn.busy, false)
        compare(btn.enabled, true)
        compare(btn.opacity, 1.0)
        compare(btn.normalBackground, Colors.accent)
        compare(btn.foregroundColor, Colors.textOnAccent)
        compare(btn.selectionBorder, true)
        compare(btn.hasIcon, false)
        compare(btn.focusPolicy, Qt.StrongFocus)
        compare(btn.Accessible.role, Accessible.Button)
    }

    function test_primary_compact_and_busy() {
        const btn = createTemporaryObject(primaryComp, root)
        btn.compact = true
        compare(btn.implicitHeight, 32)
        btn.busy = true
        compare(btn.enabled, false)
        compare(btn.opacity, 0.5)
        btn.busy = false
        compare(btn.enabled, true)
    }

    function test_primary_click_signal() {
        const btn = createTemporaryObject(primaryComp, root)
        btn.text = "Apply"
        const spy = createTemporaryObject(clickSpyComp, root, { target: btn, signalName: "clicked" })
        click(btn)
        compare(spy.count, 1)
    }

    function test_primary_disabled_ignores_click() {
        const btn = createTemporaryObject(primaryComp, root)
        btn.busy = true
        const spy = createTemporaryObject(clickSpyComp, root, { target: btn, signalName: "clicked" })
        click(btn)
        compare(spy.count, 0)
    }

    function test_primary_icon_and_accessible_name() {
        const btn = createTemporaryObject(primaryComp, root)
        btn.text = "Go"
        compare(btn.Accessible.name, "Go")
        btn.accessibleName = "Start morph"
        compare(btn.Accessible.name, "Start morph")
        btn.iconText = "★"
        compare(btn.hasIcon, true)
        btn.text = ""
        btn.accessibleName = ""
        compare(btn.Accessible.name, "")
    }

    function test_primary_focus_uses_strong_contrast_token() {
        const btn = createTemporaryObject(primaryComp, root, { text: "Focused action" })
        verify(btn !== null)
        if (btn === null)
            return
        btn.forceActiveFocus(Qt.TabFocusReason)
        tryVerify(function() { return btn.activeFocus })
        tryVerify(function() { return btn.visualFocus })
        const ring = focusRing(btn)
        verify(ring !== null, "focused primary button did not expose a focus ring")
        if (ring !== null) {
            compare(ring.border.color, Colors.focusRingStrong)
            verify(ring.border.width >= Metrics.focusRingWidth)
            verify(ring.border.color.a > 0)
        }
    }

    function test_primary_selected_alias() {
        const btn = createTemporaryObject(primaryComp, root)
        btn.checkable = true
        compare(btn.selected, false)
        btn.checked = true
        compare(btn.selected, true)
        compare(btn.Accessible.checked, true)
    }

    function test_secondary_style() {
        const btn = createTemporaryObject(secondaryComp, root)
        compare(btn.normalBackground, Colors.secondary)
        compare(btn.foregroundColor, Colors.foreground)
        compare(btn.selectionBorder, false)
        compare(btn.selectedBackground, Colors.accent)
        compare(btn.implicitHeight, Metrics.buttonHeight)
    }

    function test_ghost_style() {
        const btn = createTemporaryObject(ghostComp, root)
        compare(btn.normalBackground.a, 0)
        compare(btn.selectionBorder, false)
        compare(btn.foregroundColor, Colors.foreground)
        compare(btn.implicitHeight, Metrics.buttonHeight)
    }

    function test_icon_button_geometry() {
        const btn = createTemporaryObject(iconComp, root)
        compare(btn.implicitWidth, Metrics.desktopTargetMin)
        compare(btn.implicitHeight, Metrics.desktopTargetMin)
        compare(btn.leftPadding, 0)
        compare(btn.rightPadding, 0)
        compare(btn.display, Controls.AbstractButton.IconOnly)
        btn.iconText = "×"
        const spy = createTemporaryObject(clickSpyComp, root, { target: btn, signalName: "clicked" })
        click(btn)
        compare(spy.count, 1)
    }

    Component {
        id: clickSpyComp
        SignalSpy {}
    }
}
