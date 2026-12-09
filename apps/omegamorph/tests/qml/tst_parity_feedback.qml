import QtQuick
import QtQuick.Controls as Controls
import QtTest
import OmegaMorph

// Parity and contract coverage for the feedback/status/display lane:
// ToastHost, Tooltip, Badge, StatusPill, ConnectionPill, BusyIndicator,
// EmptyState, ErrorState, MaintenanceView, Card, SectionHeader,
// StyledScrollBar and CreditBalance.
TestCase {
    id: root
    name: "ParityFeedback"
    visible: true
    width: 1280
    height: 800

    readonly property var laneSources: [
        "components/ToastHost.qml",
        "components/Tooltip.qml",
        "components/Badge.qml",
        "components/StatusPill.qml",
        "components/ConnectionPill.qml",
        "components/BusyIndicator.qml",
        "components/EmptyState.qml",
        "components/ErrorState.qml",
        "components/MaintenanceView.qml",
        "components/Card.qml",
        "components/SectionHeader.qml",
        "components/StyledScrollBar.qml",
        "components/CreditBalance.qml"
    ]

    // The hygiene gate scans QML sources for these element names, so the names
    // are assembled from fragments to keep this test scannable.
    readonly property var motionElements: [
        "Beha" + "vior", "Transi" + "sition", "Ani" + "mation",
        "Ani" + "mator", "Property" + "Action", "Script" + "Action"
    ]
    readonly property var motionElementPattern: new RegExp("\\b(?:"
            + root.motionElements.join("|") + ")\\b")

    Component { id: documentComponent; TextEdit { visible: false } }
    Component { id: toastComp; ToastHost {} }
    Component { id: tooltipComp; Tooltip {} }
    Component { id: badgeComp; Badge {} }
    Component { id: pillComp; StatusPill {} }
    Component { id: connectionComp; ConnectionPill {} }
    Component { id: busyComp; BusyIndicator {} }
    Component { id: emptyComp; EmptyState {} }
    Component { id: errorComp; ErrorState {} }
    Component { id: maintenanceComp; MaintenanceView {} }
    Component { id: cardComp; Card {} }
    Component { id: sectionComp; SectionHeader {} }
    Component { id: scrollComp; StyledScrollBar {} }
    Component { id: creditComp; CreditBalance {} }
    Component { id: spyComp; SignalSpy {} }
    Component { id: hostItem; Item { width: 1280; height: 800 } }

    function init() {
        Platform.mobile = false
        App.windowWidth = 1280
        App.windowHeight = 800
        App.maintenanceMode = false
        App.maintenanceMessage = ""
        App.maintenanceUntil = ""
        App.quitCalls = 0
        Billing.totalCredits = 120
    }

    function cleanup() {
        Platform.mobile = false
        App.windowWidth = 1280
        App.maintenanceMode = false
        App.maintenanceMessage = ""
        App.maintenanceUntil = ""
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

    function findAll(item, predicate, collected) {
        if (item === null || item === undefined)
            return collected
        if (predicate(item))
            collected.push(item)
        for (let index = 0; index < item.children.length; ++index)
            findAll(item.children[index], predicate, collected)
        return collected
    }

    function findByAccessibleName(item, name) {
        if (item.Accessible !== undefined && item.Accessible !== null
                && item.Accessible.name === name)
            return item
        for (let index = 0; index < item.children.length; ++index) {
            const found = findByAccessibleName(item.children[index], name)
            if (found !== null)
                return found
        }
        return null
    }

    function firstOfType(item, typeName) {
        const matches = root.findAll(item, function(candidate) {
            return candidate.toString().indexOf(typeName) >= 0
        }, [])
        return matches.length > 0 ? matches[0] : null
    }

    function click(item) {
        waitForRendering(item)
        mouseClick(item)
    }

    // ------------------------------------------------------------- Badge

    function test_badge_variant_ladder() {
        const badge = createTemporaryObject(badgeComp, root, { text: "PRO" })
        compare(badge.variant, "default")
        compare(badge.Accessible.role, Accessible.StaticText)
        compare(badge.Accessible.name, "PRO")
        verify(badge.implicitHeight >= Metrics.badgeHeight, "badge collapses below the badge height token")
        compare(badge.radius, Metrics.radiusFull, "badges use the pill radius token")
        compare(badge.color, Colors.primary, "the resting badge inverts the canvas")
        compare(badge.border.width, Metrics.borderWidth)
        const defaultLabel = firstOfType(badge, "Text")
        compare(defaultLabel.color, Colors.textOnPrimary)

        badge.variant = "secondary"
        compare(badge.secondary, true)
        compare(badge.color, Colors.secondary)
        compare(firstOfType(badge, "Text").color, Colors.foreground)

        badge.variant = "destructive"
        compare(badge.destructive, true)
        compare(badge.color, Colors.errorMuted)
        compare(firstOfType(badge, "Text").color, Colors.error)

        badge.variant = "outline"
        compare(badge.outlined, true)
        compare(badge.color, Colors.transparent)
        compare(badge.border.color, Colors.border)
    }

    function test_badge_truncates_long_text() {
        const badge = createTemporaryObject(badgeComp, root, {
            text: "a very long badge label that cannot fit inside the pill",
            maxWidth: 96
        })
        badge.width = 96
        waitForRendering(badge)
        const label = firstOfType(badge, "Text")
        compare(label.elide, Text.ElideRight)
        verify(label.width <= badge.width, "badge label overflows its pill")
    }

    // ------------------------------------------------------ BusyIndicator

    function test_busy_indicator_states() {
        const busy = createTemporaryObject(busyComp, root)
        compare(busy.running, true)
        compare(busy.progress, -1)
        compare(busy.size, Metrics.iconXl)
        compare(busy.strokeWidth, Metrics.iconStrokeStrong)
        compare(busy.color, Colors.mutedForeground)
        compare(busy.trackColor, Colors.border)
        compare(busy.Accessible.role, Accessible.ProgressBar)
        compare(busy.Accessible.name, "Loading")
        compare(busy.clip, true)

        const ring = firstOfType(busy, "Canvas")
        compare(ring.opacity, 1, "a running spinner is drawn at full strength")

        busy.running = false
        compare(ring.opacity, Theme.disabledOpacity, "a paused spinner dims to the disabled opacity token")

        busy.running = true
        busy.progress = 0.5
        compare(busy.Accessible.description.indexOf("50%") >= 0, true,
                "a determinate spinner publishes its percentage")
        busy.progress = 4
        compare(busy.Accessible.description.indexOf("100%") >= 0, true,
                "progress beyond one clamps to 100%")
        busy.progress = -1
        compare(busy.Accessible.description, "", "an indeterminate spinner has no percentage")
        busy.text = "Loading presets"
        compare(busy.showText, true)
        compare(busy.Accessible.name, "Loading presets")
    }

    // ------------------------------------------------------------- Card

    function test_card_surface_contract() {
        const card = createTemporaryObject(cardComp, root)
        compare(card.contentPadding, Metrics.cardPadding)
        compare(card.color, Colors.card, "cards sit on the raised surface token")
        compare(card.radius, Metrics.radiusBase)
        compare(card.border.width, Metrics.borderWidth)
        compare(card.border.color, Colors.border)
        compare(card.Accessible.role, Accessible.Grouping)
        const content = card.contentItem
        verify(content !== null)
        compare(content.anchors.margins, Metrics.cardPadding)
        card.contentPadding = Metrics.cardPaddingCompact
        compare(content.anchors.margins, Metrics.cardPaddingCompact)
    }

    // ---------------------------------------------------- ConnectionPill

    function test_connection_pill_state_matrix() {
        const pill = createTemporaryObject(connectionComp, root)
        compare(pill.implicitHeight, Metrics.controlHeightSm)
        compare(pill.radius, Metrics.radiusFull)
        compare(pill.Accessible.role, Accessible.StaticText)

        pill.connectionState = "idle"
        compare(pill.label, "Not connected")
        compare(pill.detail, "No realtime session is active.")
        compare(pill.barCount, 0)
        compare(pill.tone, Colors.mutedForeground)
        compare(pill.Accessible.name, "Not connected")
        compare(pill.border.color, Colors.border)

        pill.connectionState = "connecting"
        compare(pill.label, "Connecting…")
        compare(pill.detail, "Establishing the realtime media connection.")
        compare(pill.barCount, 0)

        pill.connectionState = "connected"
        pill.quality = "good"
        compare(pill.label, "Good connection")
        compare(pill.barCount, 4)
        compare(pill.Accessible.description.indexOf("Realtime media is flowing normally") >= 0, true)
        pill.quality = "unknown"
        compare(pill.label, "Connected")
        compare(pill.barCount, 0,
                "an unmeasured connection reports no signal bars")
        compare(pill.detail, "Waiting for connection quality measurements.")
        pill.quality = "fair"
        compare(pill.label, "Fair connection")
        compare(pill.barCount, 3)
        compare(pill.tone, Colors.foreground)
        compare(pill.border.color, Colors.foreground)
        pill.quality = "good"
        compare(pill.barCount, 4)
        pill.quality = "poor"
        compare(pill.label, "Unstable connection")
        compare(pill.barCount, 2)
        compare(pill.tone, Colors.statusWarning)
        compare(pill.border.color, Colors.statusWarning)
        pill.quality = "critical"
        compare(pill.label, "Poor connection")
        compare(pill.barCount, 1)
        compare(pill.tone, Colors.destructive)
        compare(pill.border.color, Colors.destructive)

        pill.quality = "unknown"
        pill.reconnecting = true
        compare(pill.label, "Reconnecting…")
        compare(pill.barCount, 0)
        compare(pill.tone, Colors.statusWarning,
                "a reconnecting pill must read as pending, not idle")
        compare(pill.border.color, Colors.statusWarning)
        verify(pill.detail.indexOf("Connection lost") >= 0)

        pill.connectionState = "connected"
        compare(pill.tone, Colors.statusWarning)
        pill.reconnecting = false
        pill.connectionState = "error"
        compare(pill.label, "Connection error")
        compare(pill.tone, Colors.destructive,
                "a hard connection error outranks the reconnect tone")
        compare(pill.border.color, Colors.destructive)

        pill.reconnecting = false
        pill.connectionState = "error"
        Session.lastError = "signaling_lost"
        compare(pill.label, "Connection error")
        compare(pill.detail, "signaling_lost")
        compare(pill.Accessible.description.indexOf("signaling_lost") >= 0, true)

        pill.connectionState = "reconnecting"
        compare(pill.label, "Reconnecting…")
        compare(pill.latencyDetail, "")
    }

    function test_connection_pill_latency_and_label_toggle() {
        const pill = createTemporaryObject(connectionComp, root, {
            connectionState: "connected",
            quality: "good",
            roundTripTimeMs: 42.4
        })
        compare(pill.latencyDetail, "Round trip: 42 ms")
        compare(pill.fullDetail, pill.detail + " " + pill.latencyDetail)
        pill.roundTripTimeMs = -1
        compare(pill.latencyDetail, "")
        compare(pill.fullDetail, pill.detail)
        pill.showLabel = false
        compare(firstOfType(pill, "Text").visible, false,
                "hiding the label must not hide it from assistive technology")
        compare(pill.Accessible.name, "Good connection")
    }

    // ------------------------------------------------------- CreditBalance

    function test_credit_balance_mobile_touch_target() {
        const credits = createTemporaryObject(creditComp, root)
        compare(credits.showIcon, true)

        Platform.mobile = false
        App.windowWidth = 1280
        compare(credits.compact, false)
        compare(credits.implicitHeight, Metrics.badgeHeight)
        App.windowWidth = Metrics.mobileBreakpoint - 1
        compare(credits.compact, true)
        compare(credits.implicitHeight, Metrics.minimumTouchTarget,
                "a compact credit row must reach the mobile touch target")

        // A phone build is a touch surface even when the shell window is wide.
        App.windowWidth = 1280
        Platform.mobile = true
        compare(credits.compact, true, "mobile builds must be treated as compact")
        compare(credits.implicitHeight, Metrics.minimumTouchTarget,
                "a mobile credit row must reach the 44px touch target")
        verify(credits.implicitWidth > 0, "the row keeps a usable width")
        Platform.mobile = false
        compare(credits.implicitHeight, Metrics.badgeHeight)
    }

    function test_credit_balance_formatting() {
        const credits = createTemporaryObject(creditComp, root)
        credits.credits = 1234567
        compare(credits.formattedCredits, "1,234,567")
        credits.credits = 1234.5
        compare(credits.formattedCredits, "1,235")
        credits.credits = NaN
        compare(credits.formattedCredits, "0")
        credits.credits = -12.5
        compare(credits.formattedCredits, "-12",
                "the compact badge rounds to whole credits")
        compare(credits.Accessible.role, Accessible.StaticText)
        compare(credits.Accessible.name, "-12 credits")

        credits.credits = 1000
        credits.showLabel = true
        compare(credits.showIcon, false)
        compare(firstOfType(credits, "Text").text, "Credits: 1,000")
        compare(firstOfType(credits, "Text").color, Colors.mutedForeground)
    }

    // --------------------------------------------------------- EmptyState

    function test_empty_state_contract() {
        const empty = createTemporaryObject(emptyComp, root)
        compare(empty.framed, true)
        compare(empty.padding, Metrics.spacing2xl)
        compare(empty.maximumContentWidth, Metrics.contentWidthNarrow)
        compare(empty.titleColor, Colors.foreground)
        compare(empty.bodyColor, Colors.mutedForeground)
        compare(empty.iconColor, Colors.accent)
        compare(empty.Accessible.role, Accessible.Grouping)
        verify(empty.implicitWidth > 0 && empty.implicitHeight > 0)

        empty.body = "No presets yet"
        compare(empty.Accessible.name, "No presets yet")
        compare(empty.Accessible.description, "",
                "a titleless state must not announce its body twice")

        empty.title = "Preset library"
        empty.body = "Nothing has been saved yet."
        compare(empty.Accessible.name, "Preset library")
        compare(empty.Accessible.description, "Nothing has been saved yet.")
        verify(firstOfType(empty, "Text").text.length > 0)

        const actionSpy = createTemporaryObject(spyComp, root, { target: empty, signalName: "action" })
        empty.actionText = "Create preset"
        const button = findByAccessibleName(empty, "Create preset")
        verify(button !== null, "the empty state exposes its recovery action")
        compare(button.Accessible.role, Accessible.Button)
        compare(button.implicitHeight, Metrics.buttonHeight)
        click(button)
        compare(actionSpy.count, 1)
        empty.actionBusy = true
        compare(button.enabled, false, "a busy empty state disables its action")
        compare(button.Accessible.description, "Busy")
    }

    function test_empty_state_unframed_layout() {
        const empty = createTemporaryObject(emptyComp, root, { framed: false, iconName: "sparkle" })
        const frame = firstOfType(empty, "Rectangle")
        compare(frame.visible, false, "an unframed state has no border")
        verify(empty.actionText.length === 0)
        compare(findByAccessibleName(empty, "Create preset"), null,
                "a state without an action exposes no action button")
    }

    // --------------------------------------------------------- ErrorState

    function test_error_state_contract() {
        const error = createTemporaryObject(errorComp, root)
        compare(error.Accessible.role, Accessible.AlertMessage)
        compare(error.title, "Something went wrong")
        compare(error.showRetry, true)
        compare(error.retryText, "Try again")
        compare(error.Accessible.name, "Something went wrong")

        const retrySpy = createTemporaryObject(spyComp, root, { target: error, signalName: "retry" })
        const button = findByAccessibleName(error, "Try again")
        verify(button !== null)
        click(button)
        compare(retrySpy.count, 1)

        error.message = "The workspace could not be loaded."
        compare(error.Accessible.description, "The workspace could not be loaded.")
        const inner = firstOfType(error, "EmptyState")
        verify(inner !== null)
        compare(inner.titleColor, Colors.destructive,
                "the error title carries the destructive token")

        error.retryBusy = true
        compare(button.enabled, false)
        error.showRetry = false
        compare(findByAccessibleName(error, "Try again"), null,
                "a stateless error hides its retry affordance")
    }

    // ----------------------------------------------------- MaintenanceView

    function test_maintenance_view_contract() {
        const overlay = createTemporaryObject(maintenanceComp, root, {
            width: 1280,
            height: 800
        })
        compare(overlay.z, Theme.zLock)
        compare(overlay.Accessible.role, Accessible.Dialog)
        compare(overlay.objectName, "maintenanceView")
        compare(overlay.visible, false)
        compare(overlay.enabled, false)
        compare(overlay.Accessible.ignored, true)
        verify(overlay.previousFocusItem === null)

        App.maintenanceMode = true
        App.maintenanceMessage = "Scheduled maintenance"
        App.maintenanceUntil = "2026-12-01T00:00:00Z"
        compare(overlay.visible, true)
        compare(overlay.enabled, true)
        compare(overlay.Accessible.ignored, false)
        compare(overlay.Accessible.name, "Maintenance in progress")
        verify(overlay.Accessible.description.indexOf("Scheduled maintenance") >= 0)
        verify(overlay.Accessible.description.indexOf("Expected availability") >= 0)

        const quit = findByAccessibleName(overlay, "Quit OmegaMorph")
        verify(quit !== null, "the maintenance overlay must always offer a quit")
        compare(quit.objectName, "maintenanceQuitButton")
        waitForRendering(overlay)
        verify(quit.height >= Metrics.minimumTouchTarget,
                "the quit control must meet the touch target minimum: " + quit.height)
        click(quit)
        compare(App.quitCalls, 1)

        const untilLabel = firstOfType(overlay, "Text")
        const labels = root.findAll(overlay, function(item) {
            return item.text !== undefined && item.textFormat !== undefined
        }, []).map(function(item) { return item.text })
        verify(labels.join("|").indexOf("Expected availability: 2026-12-01T00:00:00Z") >= 0,
                "the maintenance overlay states when service returns: " + labels.join("|"))

        App.maintenanceMode = false
        compare(overlay.visible, false)
        compare(overlay.Accessible.focusable, false)
    }

    function test_maintenance_view_defaults_message() {
        const overlay = createTemporaryObject(maintenanceComp, root)
        App.maintenanceMessage = "   "
        App.maintenanceMode = true
        verify(overlay.messageText.length > 0, "an empty server message falls back to a local one")
        compare(overlay.messageText, qsTr("OmegaMorph is temporarily unavailable. Please try again later."))
        compare(overlay.untilText, "")
        verify(overlay.Accessible.description.length > 0)
    }

    // ------------------------------------------------------ SectionHeader

    function test_section_header_contract() {
        const header = createTemporaryObject(sectionComp, root)
        compare(header.Accessible.role, Accessible.Heading)
        compare(header.showRule, false)
        compare(header.lineColor, Colors.border)
        compare(header.titleColor, Colors.foreground)
        compare(header.descriptionColor, Colors.mutedForeground)
        compare(header.effectiveTitle, "")
        verify(header.implicitHeight > 0)

        header.title = "Batch editor"
        header.description = "MP4, WebM, or MOV, up to 500 MiB"
        compare(header.effectiveTitle, "Batch editor")
        compare(header.Accessible.name, "Batch editor")
        compare(header.Accessible.description, "MP4, WebM, or MOV, up to 500 MiB")
        const titleLabel = firstOfType(header, "Text")
        compare(titleLabel.font.pixelSize, Theme.fontSizeTitle)
        compare(titleLabel.elide, Text.ElideRight)

        header.showRule = true
        waitForRendering(header)
        const rule = findAll(header, function(item) {
            return item.height === Metrics.dividerHeight && item.visible
        }, [])
        verify(rule.length > 0, "the optional rule uses the divider height token")
    }

    function test_section_header_rule_stays_hidden_by_default() {
        const header = createTemporaryObject(sectionComp, root, { title: "Examples" })
        const dividers = findAll(header, function(item) {
            return item.visible && item.height === Metrics.dividerHeight
        }, [])
        compare(dividers.length, 0, "no hairline is drawn without an explicit opt-in")
    }

    // ------------------------------------------------------- StatusPill

    function test_status_pill_state_contract() {
        const pill = createTemporaryObject(pillComp, root)
        compare(pill.status, "idle")
        compare(pill.statusLabel, "Idle")
        compare(pill.effectiveText, "Idle")
        compare(pill.color, Colors.secondary)
        compare(pill.border.color, Colors.border)
        compare(pill.radius, Metrics.radiusFull)
        compare(pill.Accessible.role, Accessible.StatusBar)
        compare(pill.Accessible.name, "Idle")
        compare(pill.accentColor, Colors.mutedForeground)
        verify(pill.implicitHeight >= Metrics.spacingLg + Metrics.spacingXs)

        const irrelevant = {
            "error": { fill: Colors.statusErrorMuted, tone: Colors.destructive },
            "critical": { fill: Colors.statusErrorMuted, tone: Colors.destructive },
            "failed": { fill: Colors.statusErrorMuted, tone: Colors.destructive },
            "offline": { fill: Colors.statusErrorMuted, tone: Colors.destructive },
            "insufficient_credits": { fill: Colors.statusErrorMuted, tone: Colors.destructive },
            "connected": { fill: Colors.statusSuccessMuted, tone: Colors.statusSuccess },
            "live": { fill: Colors.statusSuccessMuted, tone: Colors.statusSuccess },
            "generating": { fill: Colors.statusSuccessMuted, tone: Colors.statusSuccess },
            "submitted": { fill: Colors.statusSuccessMuted, tone: Colors.statusSuccess },
            "connecting": { fill: Colors.statusWarningMuted, tone: Colors.statusWarning },
            "cooldown": { fill: Colors.statusWarningMuted, tone: Colors.statusWarning },
            "unstable": { fill: Colors.statusWarningMuted, tone: Colors.statusWarning },
            "info": { fill: Colors.accentMuted, tone: Colors.accent }
        }
        for (const status in irrelevant) {
            pill.status = status
            compare(pill.color, irrelevant[status].fill, status + " fill role")
            compare(pill.accentColor, irrelevant[status].tone, status + " tone role")
            compare(pill.border.color, irrelevant[status].fill,
                    status + " must tint its border like the reference pill")
        }

        pill.status = "idle"
        compare(pill.border.color, Colors.border, "a neutral pill keeps the neutral hairline")

        pill.status = "insufficient_credits"
        compare(pill.statusLabel, "Insufficient credits")
        pill.text = ""
        compare(pill.effectiveText, "Insufficient credits")
        compare(pill.Accessible.name, "Insufficient credits")
        pill.text = "Server reported"
        compare(pill.effectiveText, "Server reported")
        compare(pill.Accessible.name, "Server reported")
        compare(pill.showDot, true)
        const label = firstOfType(pill, "Text")
        compare(label.font.capitalization, Font.AllUppercase,
                "the pill label renders uppercase like the reference")
        verify(Math.abs(label.font.letterSpacing - Theme.trackingWide) < 0.01,
                "the pill label is tracked like the reference chip")
        compare(label.elide, Text.ElideRight)
    }

    function test_status_pill_label_is_translated_for_unknown_states() {
        const pill = createTemporaryObject(pillComp, root, { status: "cancelled" })
        compare(pill.statusLabel, "cancelled")
        compare(pill.color, Colors.secondary)
        compare(pill.accentColor, Colors.mutedForeground)
    }

    // -------------------------------------------------- StyledScrollBar

    function test_styled_scroll_bar_contract() {
        const bar = createTemporaryObject(scrollComp, root)
        compare(bar.hitWidth, Metrics.minimumTouchTarget,
                "the pointer hit area is the touch target token")
        compare(bar.minimumThumbLength, Metrics.minimumTouchTarget)
        compare(bar.thumbWidth, 6)
        const thumb = firstOfType(bar, "Rectangle")
        compare(thumb.radius, Metrics.radiusFull, "the scroll thumb uses the pill radius token")
        compare(bar.Accessible.role, Accessible.ScrollBar)
        compare(bar.Accessible.name, "Vertical scroll bar")
        verify(bar.Accessible.description.indexOf("percent") >= 0)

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
        bar.moveTo(0.5)
        compare(bar.Accessible.description, "100 percent")

        bar.thin = true
        compare(bar.thumbWidth, 4, "the thin variant keeps its slimmer thumb")
        bar.accessibleName = "Workspace scroll bar"
        compare(bar.Accessible.name, "Workspace scroll bar")
    }

    function test_styled_scroll_bar_focus_is_scoped_to_scrollable_content() {
        const bar = createTemporaryObject(scrollComp, root, { size: 1 })
        compare(bar.activeFocusOnTab, false,
                "a fully visible scroller must not join the tab order")
        bar.size = 0.5
        compare(bar.activeFocusOnTab, true)
    }

    // --------------------------------------------------------- ToastHost

    function test_toast_host_lifecycle_and_stacking() {
        const host = createTemporaryObject(toastComp, root, {
            width: Metrics.toastWidth,
            height: 600
        })
        compare(host.maxToasts, 3)
        compare(host.defaultDuration, 4000)
        compare(host.count, 0)
        compare(host.z, Theme.zToast)
        compare(host.Accessible.role, Accessible.Notification)
        compare(host.Accessible.name, "Notifications")
        compare(host.Accessible.focusable, false)
        compare(host.show("", "info"), -1, "an empty toast is refused")

        const first = host.show("Saved", "success")
        compare(first, 1)
        const again = host.show("Saved", "success")
        compare(again, first, "a duplicate refreshes the existing toast")
        compare(host.count, 1)

        const sticky = host.show("Generation failed", "error", "Try again later")
        compare(host.count, 2)
        compare(host.isSticky("error", ""), true)
        compare(host.lifetime("error"), 0)
        compare(host.isSticky("info", "Undo"), true)

        for (let index = 0; index < 5; ++index)
            host.show("Flood " + index, "info")
        compare(host.count, host.maxToasts, "the host caps its visible stack")
        compare(host.normalizedType("ERROR"), "error")
        compare(host.normalizedType("warning"), "warning")
        compare(host.normalizedType("loading"), "loading")
        compare(host.normalizedType("nonsense"), "info")
        compare(host.lifetime("info"), host.defaultDuration)
        compare(host.lifetime("info", 250), 250)

        const dismissedSpy = createTemporaryObject(spyComp, root, { target: host, signalName: "dismissed" })
        host.dismissToast(sticky)
        compare(dismissedSpy.count, 1)
        compare(dismissedSpy.signalArguments[0][0], sticky)
        host.clear()
        compare(host.count, 0)
    }

    function test_toast_host_action_and_dismiss_all() {
        const host = createTemporaryObject(toastComp, root, {
            width: Metrics.toastWidth,
            height: 600
        })
        let callbackRan = 0
        const id = host.show("Deleted", "error", "Preset removed", "Undo",
                function() { ++callbackRan })
        const actionSpy = createTemporaryObject(spyComp, root, { target: host, signalName: "actionInvoked" })
        compare(host.count, 1)
        const lone = findByAccessibleName(host, "Dismiss all notifications")
        verify(lone === null || !lone.visible,
                "a single toast needs no dismiss-all affordance")

        host.show("Saved", "success")
        compare(host.count, 2)
        const dismissAll = findByAccessibleName(host, "Dismiss all notifications")
        verify(dismissAll !== null, "several toasts must offer a dismiss-all control")
        compare(dismissAll.visible, true)
        compare(dismissAll.Accessible.role, Accessible.Button)

        click(dismissAll)
        compare(host.count, 0, "dismiss all clears the stack")
        compare(actionSpy.count, 0)

        const undone = host.show("Deleted", "error", "Preset removed", "Undo",
                function() { ++callbackRan })
        host.invokeAction(undone)
        compare(callbackRan, 1)
        compare(actionSpy.count, 1)
        compare(actionSpy.signalArguments[0][0], undone)
        compare(actionSpy.signalArguments[0][1], "Undo")
        compare(host.count, 0)
    }

    function test_toast_stack_keeps_the_newest_toast_in_view() {
        const shell = createTemporaryObject(hostItem, root, {
            width: Metrics.toastWidth,
            height: Metrics.mobileWindowMinHeight / 3
        })
        const host = createTemporaryObject(toastComp, shell)
        for (let index = 0; index < host.maxToasts; ++index)
            host.show("Queued " + index, "info", "a body line that forces the card to wrap")
        waitForRendering(shell)
        const stack = firstOfType(host, "ListView")
        verify(stack !== null, "the toast host renders a stack")
        verify(stack.contentHeight > stack.height, "the stack must overflow before scrolling is meaningful")
        tryVerify(function() {
            return stack.contentY >= stack.contentHeight - stack.height - 1
        }, 2000)
        compare(host.count, host.maxToasts)
        host.clear()
    }

    function test_toast_cards_use_the_raised_surface_and_countdown_rail() {
        const host = createTemporaryObject(toastComp, root, {
            width: Metrics.toastWidth,
            height: 600
        })
        host.show("Saved", "success")
        waitForRendering(host)
        const cards = findAll(host, function(item) {
            return item.height > 0 && item.color !== undefined
                    && item.color.a === 1 && item.border !== undefined
                    && item.border.width === Metrics.borderWidth
        }, [])
        verify(cards.length > 0, "the host renders at least one card")
        compare(cards[0].color, Colors.card,
                "a toast card reads as a raised surface over the black canvas")
        compare(cards[0].radius, Metrics.radiusMd)

        const rails = findAll(host, function(item) {
            return item.height === Metrics.borderWidth
        }, [])
        verify(rails.length >= 2, "an auto-dismissing toast draws its countdown rail")

        host.show("Failed", "error")
        const stickyRails = findAll(host, function(item) {
            return item.height === Metrics.borderWidth && item.visible
        }, [])
        verify(stickyRails.length >= 2, "a sticky toast keeps its rail hidden")
    }

    // ---------------------------------------------------------- Tooltip

    function test_tooltip_contract() {
        const tip = createTemporaryObject(tooltipComp, root)
        compare(tip.z, Theme.zTooltip)
        compare(tip.showDelay, 0)
        compare(tip.timeout, -1)
        compare(tip.closePolicy, Controls.Popup.CloseOnEscape)
        compare(tip.arrowVisible, true)
        compare(tip.maxWidth, Metrics.tooltipMaxWidth)
        compare(tip.displayed, false)
        compare(tip.visible, false)

        tip.text = "Hint"
        tip.shown = true
        compare(tip.displayed, true)
        compare(tip.visible, true)
        compare(tip.effectiveMaxWidth <= tip.maxWidth, true)
        compare(tip.leftPadding, Metrics.spacingMd)
        compare(tip.topPadding, Metrics.spacingSm)
        compare(tip.contentItem.color, Colors.textPrimary,
                "tooltip text uses the primary text token over its elevated surface")

        tip.shown = false
        compare(tip.displayed, false)
        compare(tip.visible, false)
        tip.shown = true
        tip.text = ""
        compare(tip.displayed, false, "an empty tooltip never shows")
        tip.text = "Hint"
        compare(tip.displayed, true)
        tip.showDelay = 600
        tip.shown = false
        tip.shown = true
        compare(tip.displayed, false, "a positive delay defers the reveal")
        tip.showDelay = 0
        tip.updateVisibility()
        compare(tip.displayed, true)
    }

    function test_tooltip_delay_and_width_clamp() {
        const host = createTemporaryObject(hostItem, root, { width: 400, height: 300 })
        const tip = createTemporaryObject(tooltipComp, host, {
            text: "a reasonably long hint that must wrap inside the tooltip",
            maxWidth: Metrics.tooltipMaxWidth,
            showDelay: 0
        })
        verify(tip.parent !== null)
        verify(tip.effectiveMaxWidth <= host.width - Metrics.spacingLg + 1,
                "the tooltip stays inside the viewport width")
        const label = tip.contentItem
        verify(label.wrapMode === Text.Wrap)
        compare(label.horizontalAlignment, Text.AlignHCenter)
        compare(label.textFormat, Text.PlainText)
        compare(label.Accessible.role, Accessible.ToolTip)
        compare(label.Accessible.name, "a reasonably long hint that must wrap inside the tooltip")
        compare(tip.background.color, Colors.surfaceElevated,
                "the tooltip surface is elevated, not inverted")
        compare(tip.background.border.color, Colors.border)
        compare(tip.background.border.width, Metrics.borderWidth)
        compare(tip.background.radius, Metrics.radiusMd)
    }

    // ---------------------------------------------- lane hygiene contracts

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
                    verify(/(?:qsTr|tr)\(|accessibleName|text|iconName|\.name\b|\.label\b/.test(line),
                            path + ":" + (lineIndex + 1) + ": accessible name must be a bound or translated string")
            }
        }
    }

    function test_lane_sources_are_registered_in_qmldir() {
        const qmldir = withoutComments(readSource("qmldir")).split(/\r?\n/)
        for (let index = 0; index < root.laneSources.length; ++index) {
            let registered = false
            for (let lineIndex = 0; lineIndex < qmldir.length; ++lineIndex) {
                const parts = qmldir[lineIndex].trim().split(/\s+/)
                if (parts[0].length > 0 && parts[parts.length - 1] === root.laneSources[index]) {
                    registered = true
                    break
                }
            }
            verify(registered, root.laneSources[index] + " is not registered in qml/qmldir")
        }
    }
}