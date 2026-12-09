import QtQuick
import QtTest
import QtQuick.Controls as Controls
import OmegaMorph

TestCase {
    id: root
    name: "MediaIndependentComponents"
    visible: true

    function click(item) {
        waitForRendering(item)
        mouseClick(item)
    }

    Component { id: badgeComp; Badge {} }
    Component { id: busyComp; BusyIndicator {} }
    Component { id: cardComp; Card {} }
    Component { id: emptyComp; EmptyState {} }
    Component { id: errorComp; ErrorState {} }
    Component { id: formComp; FormField {} }
    Component { id: multiComp; ProductMultiSelect {} }
    Component { id: searchComp; SearchField {} }
    Component { id: sectionComp; SectionHeader {} }
    Component { id: pillComp; StatusPill {} }
    Component { id: scrollComp; StyledScrollBar {} }
    Component { id: switchComp; Switch {} }
    Component { id: fieldComp; TextField {} }
    Component { id: toastComp; ToastHost {} }
    Component { id: tipComp; Tooltip {} }
    Component { id: avatarComp; Avatar {} }
    Component { id: creditComp; CreditBalance {} }
    Component { id: connComp; ConnectionPill {} }
    Component { id: spyComp; SignalSpy {} }

    function findByAccessibleName(item, name) {
        if (item.Accessible !== undefined && item.Accessible.name === name)
            return item
        for (let i = 0; i < item.children.length; ++i) {
            const found = findByAccessibleName(item.children[i], name)
            if (found !== null)
                return found
        }
        return null
    }

    function test_badge_variants() {
        const badge = createTemporaryObject(badgeComp, root)
        compare(badge.variant, "default")
        compare(badge.secondary, false)
        compare(badge.destructive, false)
        compare(badge.outlined, false)
        compare(badge.color, Colors.primary)
        compare(badge.radius, Metrics.radiusFull)
        badge.variant = "secondary"
        compare(badge.secondary, true)
        compare(badge.color, Colors.secondary)
        badge.variant = "destructive"
        compare(badge.destructive, true)
        compare(badge.color.a < 1, true)
        badge.variant = "outline"
        compare(badge.outlined, true)
        compare(badge.color.a, 0)
        compare(badge.border.color, Colors.border)
        badge.text = "PRO"
        compare(badge.Accessible.name, "PRO")
        verify(badge.implicitHeight > 0)
        verify(badge.implicitWidth <= badge.maxWidth)
    }

    function test_busy_indicator() {
        const busy = createTemporaryObject(busyComp, root)
        compare(busy.running, true)
        compare(busy.size, 32)
        compare(busy.progress, -1)
        compare(busy.showText, false)
        compare(busy.Accessible.role, Accessible.ProgressBar)
        busy.text = "Loading presets"
        compare(busy.showText, true)
        compare(busy.Accessible.name, "Loading presets")
        busy.progress = 0.5
        compare(busy.Accessible.description.indexOf("50%") >= 0, true)
    }

    function test_card() {
        const card = createTemporaryObject(cardComp, root)
        compare(card.contentPadding, Metrics.spacingXl)
        compare(card.color, Colors.card)
        compare(card.radius, Metrics.radiusBase)
        compare(card.border.color, Colors.border)
        verify(card.contentItem !== null)
        card.contentPadding = 8
        compare(card.contentItem.anchors.margins, 8)
    }

    function test_empty_state_action() {
        const empty = createTemporaryObject(emptyComp, root)
        compare(empty.implicitWidth, Metrics.dialogWidthSmall)
        compare(empty.framed, true)
        empty.actionText = "Create preset"
        const spy = createTemporaryObject(spyComp, root, { target: empty, signalName: "action" })
        const button = findByAccessibleName(empty, "Create preset")
        verify(button !== null)
        compare(button.enabled, true)
        click(button)
        compare(spy.count, 1)
        empty.actionBusy = true
        compare(button.enabled, false)
    }

    function test_error_state_retry() {
        const err = createTemporaryObject(errorComp, root)
        compare(err.title, "Something went wrong")
        compare(err.showRetry, true)
        const spy = createTemporaryObject(spyComp, root, { target: err, signalName: "retry" })
        const button = findByAccessibleName(err, "Try again")
        verify(button !== null)
        click(button)
        compare(spy.count, 1)
        err.showRetry = false
        compare(findByAccessibleName(err, "Try again"), null)
        compare(err.Accessible.role, Accessible.AlertMessage)
    }

    function test_form_field_value_flow() {
        const field = createTemporaryObject(formComp, root)
        compare(field.controlHeight, Metrics.inputHeight)
        field.multiline = true
        compare(field.controlHeight, 120)
        field.multiline = false
        const spy = createTemporaryObject(spyComp, root, { target: field, signalName: "edited" })
        field.updateValue("hello")
        compare(field.value, "hello")
        compare(spy.count, 1)
        compare(spy.signalArguments[0][0], "hello")
        field.updateValue("hello")
        compare(spy.count, 1)
        field.focusInput()
    }

    function test_product_multi_select() {
        const multi = createTemporaryObject(multiComp, root)
        multi.options = ["Lucy", "Lucy Realtime", "Lucy Restyle"]
        compare(multi.selectedValues.length, 0)
        multi.toggleValue("Lucy")
        compare(multi.selectedValues, ["Lucy"])
        multi.toggleValue("Lucy Restyle")
        compare(multi.selectedValues, ["Lucy", "Lucy Restyle"])
        multi.toggleValue("Lucy")
        compare(multi.selectedValues, ["Lucy Restyle"])
        multi.errorText = "Pick one"
        compare(multi.errorText, "Pick one")
    }

    function test_search_field_clear() {
        const search = createTemporaryObject(searchComp, root)
        const spy = createTemporaryObject(spyComp, root, { target: search, signalName: "cleared" })
        search.text = "cyber"
        const clearButton = findByAccessibleName(search, "Clear search")
        verify(clearButton !== null)
        compare(clearButton.visible, true)
        click(clearButton)
        compare(search.text, "")
        compare(spy.count, 1)
        compare(clearButton.visible, false)
    }

    function test_section_header() {
        const header = createTemporaryObject(sectionComp, root)
        compare(header.effectiveTitle, "")
        header.text = "Presets"
        compare(header.effectiveTitle, "Presets")
        header.title = "Library"
        compare(header.effectiveTitle, "Library")
        compare(header.showRule, false)
        compare(header.Accessible.role, Accessible.Heading)
        compare(header.Accessible.name, "Library")
    }

    function test_status_pill_classification() {
        const pill = createTemporaryObject(pillComp, root)
        compare(pill.status, "idle")
        compare(pill.statusLabel, "Idle")
        compare(pill.error, false)
        compare(pill.color, Colors.secondary)
        pill.status = "ERROR"
        compare(pill.normalizedStatus, "error")
        compare(pill.error, true)
        compare(pill.accentColor, Colors.destructive)
        compare(pill.statusLabel, "Error")
        pill.status = "live"
        compare(pill.active, true)
        compare(pill.accentColor, pill.successColor)
        pill.status = "connecting"
        compare(pill.pending, true)
        compare(pill.accentColor, pill.warningColor)
        pill.status = "info"
        compare(pill.informative, true)
        compare(pill.accentColor, Colors.accent)
        pill.status = "insufficient_credits"
        compare(pill.error, true)
        compare(pill.statusLabel, "Insufficient credits")
        pill.status = "custom-thing"
        compare(pill.statusLabel, "custom-thing")
        pill.text = "Override"
        compare(pill.effectiveText, "Override")
        pill.text = ""
        compare(pill.effectiveText, "custom-thing")
    }

    function test_styled_scroll_bar() {
        const bar = createTemporaryObject(scrollComp, root)
        compare(bar.hitWidth, 44)
        compare(bar.thumbWidth, 6)
        bar.thin = true
        compare(bar.thumbWidth, 4)
        compare(bar.minimumThumbLength, 44)
        bar.size = 0.5
        bar.position = 0
        bar.moveTo(2)
        compare(bar.position, 0.5)
        bar.moveTo(-1)
        compare(bar.position, 0)
        bar.stepSize = 0.2
        bar.page(1)
        compare(bar.position, 0.5)
        bar.page(-1)
        compare(bar.position, 0)
    }

    function test_switch_toggle_signals() {
        const sw = createTemporaryObject(switchComp, root)
        compare(sw.checked, false)
        compare(sw.implicitWidth, 44)
        compare(sw.implicitHeight, 44)
        compare(sw.Accessible.role, Accessible.Switch)
        const toggledSpy = createTemporaryObject(spyComp, root, { target: sw, signalName: "toggled" })
        const clickedSpy = createTemporaryObject(spyComp, root, { target: sw, signalName: "clicked" })
        sw.requestToggle()
        compare(toggledSpy.count, 1)
        compare(toggledSpy.signalArguments[0][0], true)
        compare(clickedSpy.count, 1)
        compare(sw.checked, false)
        sw.checked = true
        sw.requestToggle()
        compare(toggledSpy.signalArguments[1][0], false)
        sw.enabled = false
        sw.requestToggle()
        compare(toggledSpy.count, 2)
        compare(sw.opacity, 0.5)
    }

    function test_text_field_defaults() {
        const field = createTemporaryObject(fieldComp, root)
        compare(field.implicitHeight, 36)
        compare(field.focusPolicy, Qt.StrongFocus)
        compare(field.Accessible.role, Accessible.EditableText)
        field.placeholderText = "Prompt"
        compare(field.Accessible.name, "Prompt")
        field.accessibleName = "Morph prompt"
        compare(field.Accessible.name, "Morph prompt")
        field.enabled = false
        compare(field.opacity, 0.5)
    }

    function test_toast_host_lifecycle() {
        const host = createTemporaryObject(toastComp, root)
        host.width = 400
        host.height = 600
        compare(host.count, 0)
        compare(host.show("", "info"), -1)
        const first = host.show("Saved", "success")
        compare(first, 1)
        compare(host.count, 1)
        const again = host.show("Saved", "success")
        compare(again, first)
        compare(host.count, 1)
        const second = host.show("Other", "error")
        compare(host.count, 2)
        const dismissedSpy = createTemporaryObject(spyComp, root, { target: host, signalName: "dismissed" })
        host.dismissToast(second)
        compare(dismissedSpy.count, 1)
        compare(dismissedSpy.signalArguments[0][0], second)
        compare(host.count, 1)
        for (let i = 0; i < 5; ++i)
            host.show("Flood " + i, "info")
        compare(host.count, host.maxToasts)
        compare(host.maxToasts, 3)
        compare(host.normalizedType("ERROR"), "error")
        compare(host.normalizedType("weird"), "info")
        compare(host.lifetime("loading"), 0)
        compare(host.lifetime("info"), host.defaultDuration)
        compare(host.lifetime("info", 250), 250)
        host.clear()
        compare(host.count, 0)
    }

    function test_toast_host_action() {
        const host = createTemporaryObject(toastComp, root)
        host.width = 400
        host.height = 600
        let callbackRan = 0
        const id = host.show("Deleted", "error", "Preset removed", "Undo", function() { ++callbackRan })
        const spy = createTemporaryObject(spyComp, root, { target: host, signalName: "actionInvoked" })
        host.invokeAction(id)
        compare(spy.count, 1)
        compare(spy.signalArguments[0][0], id)
        compare(spy.signalArguments[0][1], "Undo")
        compare(callbackRan, 1)
        compare(host.count, 0)
    }

    function test_tooltip_visibility() {
        const tip = createTemporaryObject(tipComp, root)
        compare(tip.displayed, false)
        compare(tip.visible, false)
        compare(tip.z, Theme.zTooltip)
        tip.text = "Hint"
        tip.shown = true
        compare(tip.displayed, true)
        compare(tip.visible, true)
        compare(tip.effectiveMaxWidth <= tip.maxWidth, true)
        tip.shown = false
        compare(tip.displayed, false)
        tip.shown = true
        tip.text = ""
        compare(tip.displayed, false)
    }

    function test_tooltip_clipping_detection() {
        const tip = createTemporaryObject(tipComp, root)
        compare(tip.displayed, false)
        tip.text = "Hint"
        tip.shown = true
        tip.updateVisibility()
        compare(tip.displayed, true)
        compare(tip.visible, true)
        compare(tip.contentItem.Accessible.role, Accessible.ToolTip)
        compare(tip.contentItem.Accessible.name, "Hint")
        tip.shown = false
        tip.updateVisibility()
        compare(tip.displayed, false)
        compare(tip.visible, false)
        tip.shown = true
        tip.text = ""
        tip.updateVisibility()
        compare(tip.displayed, false)
    }

    function test_avatar_initials() {
        const avatar = createTemporaryObject(avatarComp, root)
        compare(avatar.objectName, "avatar")
        compare(avatar.implicitWidth, Metrics.avatarSizeMd)
        compare(avatar.displayName, "User")
        compare(avatar.initials, "U")
        avatar.profile = null
        avatar.name = "Ada Lovelace"
        avatar.email = ""
        compare(avatar.displayName, "Ada Lovelace")
        compare(avatar.initials, "AL")
        avatar.name = ""
        avatar.email = "grace@example.com"
        compare(avatar.initials, "G")
        avatar.profile = { display_name: "  Nikola Tesla " }
        avatar.name = ""
        avatar.email = ""
        compare(avatar.displayName, "Nikola Tesla")
        compare(avatar.initials, "NT")
    }

    function test_credit_balance_formatting() {
        const credits = createTemporaryObject(creditComp, root)
        compare(credits.objectName, "creditBalance")
        credits.credits = 1234567
        compare(credits.formattedCredits, "1,234,567")
        credits.credits = 1234.5
        compare(credits.formattedCredits, "1,235")
        credits.showLabel = true
        compare(credits.formattedCredits, "1,234.5")
        credits.credits = -12.5
        compare(credits.formattedCredits, "-12.5")
        credits.showLabel = false
        credits.credits = NaN
        compare(credits.formattedCredits, "0")
        credits.credits = 0
        compare(credits.formattedCredits, "0")
        compare(credits.showIcon, true)
        credits.showLabel = true
        compare(credits.showIcon, false)
        compare(credits.Accessible.name.indexOf("0 credits") >= 0, true)
    }

    function test_connection_pill_states() {
        const pill = createTemporaryObject(connComp, root)
        pill.connectionState = "idle"
        compare(pill.label, "Not connected")
        compare(pill.barCount, 0)
        pill.connectionState = "error"
        compare(pill.label, "Connection error")
        compare(pill.tone, Colors.destructive)
        pill.connectionState = "connected"
        pill.quality = "poor"
        compare(pill.label, "Unstable connection")
        compare(pill.barCount, 2)
        pill.quality = "good"
        compare(pill.label, "Good connection")
        compare(pill.barCount, 4)
        pill.reconnecting = true
        compare(pill.label, "Reconnecting…")
        compare(pill.barCount, 0)
        pill.reconnecting = false
        pill.roundTripTimeMs = 42
        compare(pill.latencyDetail.indexOf("42") >= 0, true)
        compare(pill.fullDetail.indexOf(pill.detail) >= 0, true)
        pill.roundTripTimeMs = -1
        compare(pill.latencyDetail, "")
    }

    Component {
        id: clipperComp
        Item {
            clip: true
            width: 100
            height: 100
        }
    }
}
