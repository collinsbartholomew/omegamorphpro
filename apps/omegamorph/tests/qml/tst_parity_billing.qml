import QtQuick
import QtQuick.Controls as Controls
import QtTest
import OmegaMorph

TestCase {
    id: root
    name: "ParityBilling"
    visible: true
    width: 1280
    height: 800

    Component { id: spyComponent; SignalSpy {} }
    Component { id: windowHostComponent; Controls.ApplicationWindow { visible: true; color: Colors.background } }
    Component { id: documentComponent; TextEdit { visible: false } }

    // Every billing source this lane owns. Each one is loaded by relative path
    // so a missing, unloadable, or unregistered file fails here instead of
    // silently disappearing from the billing page.
    readonly property var laneSources: [
        "pages/BillingPage.qml",
        "billing/AddCreditsDialog.qml",
        "billing/BalanceCard.qml",
        "billing/ContractLimitsCard.qml",
        "billing/PackageCard.qml",
        "billing/PackageSelector.qml",
        "billing/PaymentStatusCard.qml",
        "billing/TransactionHistory.qml"
    ]

    readonly property var serverPackages: [
        { key: "basic", name: "Spark", credits: 500, price_usd: 5, price_ngn_kobo: 750000, popular: false },
        { key: "mid", name: "Studio", credits: 3000, price_usd: 20, price_ngn_kobo: 3000000, popular: true }
    ]

    // Fixtures --------------------------------------------------------------

    function init() {
        resetBilling()
    }

    function cleanup() {
        App.billingCreditsPerSecond = 0.0
        App.billingHdMultiplier = 0.0
        App.activeDialog = ""
        App.dialogData = null
        resetBilling()
    }

    function resetBilling() {
        App.billingCreditsPerSecond = 0.0
        App.billingHdMultiplier = 0.0
        Billing.reset()
        Billing.creditBalance = 100
        Billing.bonusBalance = 20
        Billing.totalCredits = 120
        Billing.balanceLoaded = true
        Billing.balanceLoading = false
        Billing.balanceError = ""
        Billing.packages = [
            { key: "starter", name: "Starter", credits: 100, price_usd: 10, price_ngn_kobo: 150000, popular: true },
            { key: "pro", name: "Pro", credits: 500, price_usd: 40, price_ngn_kobo: 600000, popular: false }
        ]
        Billing.providers = ["paystack", "nowpayments"]
        Billing.currency = "USD"
        Billing.selectedPackageKey = "starter"
        Billing.selectedProvider = "paystack"
        Billing.customSelected = false
        Billing.customAmountUsd = 0
        Billing.packagesLoaded = true
        Billing.packagesLoading = false
        Billing.packagesError = ""
        Billing.canCheckout = true
        Billing.checkoutUnavailableReason = ""
        Billing.transactions = []
        Billing.transactionCount = 0
        Billing.ledgerLoaded = true
        Billing.ledgerLoading = false
        Billing.ledgerError = ""
        Billing.orderBusy = false
        Billing.canVerify = false
        Billing.canCancel = false
        Billing.polling = false
        Billing.pollInFlight = false
        Billing.pollExhausted = false
        Billing.paymentErrorRetryable = false
        Billing.clearCompletedOrder()
        Billing.clearPaymentError()
    }

    // Helpers ---------------------------------------------------------------

    function readDocument(url) {
        const editor = createTemporaryObject(documentComponent, root)
        editor.textDocument.source = url
        tryVerify(function() { return editor.textDocument.status === 2 || editor.textDocument.status === 5 }, 2000)
        const result = { status: editor.textDocument.status, text: editor.text }
        editor.destroy()
        return result
    }

    // The banned motion element names are assembled at runtime: writing them
    // out literally in a test would trip the very gate this assertion mirrors.
    function motionExpression() {
        const animation = "Anim" + "ation"
        const tokens = ["Behav" + "ior", "Trans" + "ition", "Anim" + "ator", animation]
        return new RegExp("\\b(?:" + tokens.join("|") + "|[A-Z][A-Za-z0-9_]*" + animation + ")\\b")
    }

    function withoutComments(text) {
        let result = text.replace(/\/\*[\s\S]*?\*\//g, function(match) {
            return match.replace(/[^\n]/g, "")
        })
        result = result.replace(/\/\/[^\n]*/g, "")
        return result
    }

    function walk(item, visit, seen) {
        if (item === null || item === undefined)
            return
        if (seen === undefined)
            seen = []
        if (seen.indexOf(item) >= 0)
            return
        seen.push(item)
        visit(item)
        const lists = []
        if (item.children !== undefined && item.children !== null)
            lists.push(item.children)
        if (item.contentData !== undefined && item.contentData !== null)
            lists.push(item.contentData)
        for (let index = 0; index < lists.length; ++index) {
            const entries = lists[index]
            if (entries.length === undefined)
                continue
            for (let entry = 0; entry < entries.length; ++entry)
                walk(entries[entry], visit, seen)
        }
    }

    function findByObjectName(item, objectName) {
        let found = null
        walk(item, function(entry) {
            if (found === null && entry.objectName === objectName)
                found = entry
        })
        return found
    }

    function findText(item, text) {
        let found = null
        walk(item, function(entry) {
            if (found === null && entry.text !== undefined && entry.text === text)
                found = entry
        })
        return found
    }

    function effectivelyVisible(item) {
        let current = item
        while (current !== null && current !== undefined) {
            if (current.visible === false)
                return false
            current = current.parent
        }
        return true
    }

    function findShownText(item, text) {
        const found = findText(item, text)
        return found !== null && root.effectivelyVisible(found) ? found : null
    }

    function findButtonByName(item, name) {
        let found = null
        walk(item, function(entry) {
            if (found === null && entry.Accessible !== undefined && entry.Accessible !== null
                    && entry.Accessible.role === Accessible.Button && entry.Accessible.name === name)
                found = entry
        })
        return found
    }

    function allButtons(item) {
        const buttons = []
        walk(item, function(entry) {
            if (entry.Accessible !== undefined && entry.Accessible !== null
                    && entry.Accessible.role === Accessible.Button)
                buttons.push(entry)
        })
        return buttons
    }

    function makeLane(source, parent, properties) {
        const component = Qt.createComponent(Qt.resolvedUrl("../../qml/" + source))
        compare(component.status, Component.Ready, source + ": " + String(component.errorString()))
        if (component.status !== Component.Ready)
            return null
        const item = properties === undefined
                ? createTemporaryObject(component, parent === undefined ? root : parent)
                : createTemporaryObject(component, parent === undefined ? root : parent, properties)
        verify(item !== null, source + ": object creation failed")
        return item
    }

    function makePage() {
        return makeLane("pages/BillingPage.qml", root, { width: 1024, height: 900, autoRefresh: false })
    }

    function makeStatusCard() {
        return makeLane("billing/PaymentStatusCard.qml", root, { width: 900, height: 640 })
    }

    function setPaymentError(message, code, status, operationId, retryable) {
        Billing.paymentError = message
        Billing.paymentErrorCode = code
        Billing.paymentErrorStatus = status
        Billing.paymentErrorOperationId = operationId
        Billing.paymentErrorRetryable = retryable === undefined ? false : retryable
    }

    function setOrderState(stateName, status, pending) {
        Billing.currentOrderId = "order_lane_test"
        Billing.orderStateName = stateName
        Billing.orderStatus = status === undefined ? stateName : status
        Billing.paymentPending = pending === undefined ? true : pending
        Billing.pendingDeepLink = false
        Billing.pendingOrderRestored = false
        Billing.orderBusy = false
        Billing.canVerify = Billing.paymentPending
        Billing.canCancel = Billing.paymentPending
    }

    // Tests -----------------------------------------------------------------

    function test_lane_sources_load_and_are_registered_in_qmldir() {
        const qmldir = readDocument(Qt.resolvedUrl("../../qml/qmldir"))
        compare(qmldir.status, 2, "qml/qmldir is unreadable")
        const lines = qmldir.text.split(/\r?\n/)
        for (let index = 0; index < root.laneSources.length; ++index) {
            const source = root.laneSources[index]
            const component = Qt.createComponent(Qt.resolvedUrl("../../qml/" + source))
            compare(component.status, Component.Ready, source + ": " + String(component.errorString()))
            let registered = false
            for (let line = 0; line < lines.length; ++line) {
                if (lines[line].trim().indexOf(source) >= 0)
                    registered = true
            }
            verify(registered, source + " is missing from qml/qmldir")
        }
    }

    function test_packages_render_the_server_payload() {
        Billing.packages = root.serverPackages
        const selector = makeLane("billing/PackageSelector.qml", root, { width: 900, height: 700 })
        verify(selector !== null)
        waitForRendering(selector)

        Billing.selectedPackageKey = "mid"
        const basic = findByObjectName(selector, "billingPackageCard_basic")
        const studio = findByObjectName(selector, "billingPackageCard_mid")
        verify(basic !== null, "the basic package card must render from server data")
        verify(studio !== null, "the mid package card must render from server data")
        verify(basic.Accessible.checked === false, "the popular package must be the selected card")
        compare(studio.Accessible.checked, true)
        verify(findText(selector, "500 CREDITS") !== null)
        verify(findText(selector, "5 USD") !== null)
        verify(findText(selector, "7,500 NGN") !== null)
        verify(findText(selector, "3,000 CREDITS") !== null)
        verify(findText(selector, "20 USD") !== null)
        verify(findText(selector, "30,000 NGN") !== null)
        verify(findText(selector, "POPULAR") !== null, "the popular flag comes from the server payload")
        verify(findText(selector, "Spark") !== null)
        verify(findText(selector, "Studio") !== null)

        // A different catalog must drive the same view: nothing is baked in.
        Billing.packages = [
            { key: "solo", name: "Nova", credits: 1, price_usd: 1, price_ngn_kobo: 1500, popular: false }
        ]
        waitForRendering(selector)
        verify(findText(selector, "Nova") !== null)
        verify(findText(selector, "1 CREDITS") !== null)
        verify(findText(selector, "1 USD") !== null)
        verify(findText(selector, "15 NGN") !== null)
        verify(findText(selector, "Spark") === null, "a stale package must not survive a catalog refresh")
        verify(findText(selector, "5 USD") === null, "a stale price must not survive a catalog refresh")
    }

    function test_package_estimates_follow_the_bootstrap_rates() {
        Billing.packages = root.serverPackages
        App.billingCreditsPerSecond = 0.0
        App.billingHdMultiplier = 0.0
        const selector = makeLane("billing/PackageSelector.qml", root, { width: 900, height: 700 })
        verify(selector !== null)
        waitForRendering(selector)
        verify(findShownText(selector, "ABOUT 25 MIN OF GENERATION") === null,
                "without a published rate the estimate must be omitted")

        App.billingCreditsPerSecond = 2.0
        waitForRendering(selector)
        verify(findShownText(selector, "ABOUT 25 MIN OF GENERATION") !== null)
        verify(findShownText(selector, "ABOUT 4 MIN OF GENERATION") !== null)
        verify(findShownText(selector, "ABOUT 12 MIN AT THE HD RATE") === null,
                "the HD estimate requires a published HD multiplier")

        App.billingHdMultiplier = 2.0
        waitForRendering(selector)
        verify(findShownText(selector, "ABOUT 12 MIN AT THE HD RATE") !== null)
        verify(findShownText(selector, "ABOUT 2 MIN AT THE HD RATE") !== null)

        const studio = findByObjectName(selector, "billingPackageCard_mid")
        verify(studio !== null)
        compare(studio.Accessible.name,
                "Studio, 3,000 CREDITS, 20 USD, ABOUT 25 MIN OF GENERATION, ABOUT 12 MIN AT THE HD RATE, SAVE 33%")

        App.billingHdMultiplier = 0.0
        App.billingCreditsPerSecond = 0.0
        waitForRendering(selector)
        verify(findShownText(selector, "ABOUT 25 MIN OF GENERATION") === null)
        verify(findShownText(selector, "ABOUT 12 MIN AT THE HD RATE") === null)
    }

    function test_savings_badge_is_derived_from_the_server_catalogue() {
        Billing.packages = root.serverPackages
        const selector = makeLane("billing/PackageSelector.qml", root, { width: 900, height: 700 })
        verify(selector !== null)
        waitForRendering(selector)
        const studio = findByObjectName(selector, "billingPackageCard_mid")
        verify(studio !== null)
        compare(studio.savingsPercent, 33)
        verify(findText(selector, "SAVE 33%") !== null)

        const basic = findByObjectName(selector, "billingPackageCard_basic")
        verify(basic !== null)
        compare(basic.savingsPercent, 0, "the baseline package cannot save against itself")
    }

    function test_provider_selection_is_limited_to_server_advertised_providers() {
        Billing.providers = ["paystack", "nowpayments"]
        const selector = makeLane("billing/PackageSelector.qml", root, { width: 900, height: 700 })
        verify(selector !== null)
        waitForRendering(selector)
        verify(findByObjectName(selector, "billingProvider_paystack") !== null)
        verify(findByObjectName(selector, "billingProvider_nowpayments") !== null)
        verify(findByObjectName(selector, "billingProvider_flutterwave") === null,
                "a provider the server does not advertise must never be offered")
        verify(findByObjectName(selector, "billingProvider_manual") === null)

        Billing.providers = ["flutterwave"]
        waitForRendering(selector)
        verify(findByObjectName(selector, "billingProvider_paystack") === null,
                "a provider the server dropped must never be offered")
        const flutterwave = findByObjectName(selector, "billingProvider_flutterwave")
        verify(flutterwave !== null)
        flutterwave.clicked()
        compare(Billing.selectedProvider, "flutterwave",
                "selecting an advertised provider must reach the billing model")
    }

    function test_payment_method_cards_explain_each_rail() {
        Billing.providers = ["paystack", "nowpayments", "flutterwave"]
        const selector = makeLane("billing/PackageSelector.qml", root, { width: 1100, height: 700 })
        verify(selector !== null)
        waitForRendering(selector)

        for (const provider of ["paystack", "nowpayments", "flutterwave"]) {
            const card = findByObjectName(selector, "billingProvider_" + provider)
            verify(card !== null, "the " + provider + " rail must render as a card")
            verify(card.providerValue === provider,
                    "the card must carry its machine id for the accessibility label")
            verify(card.providerName.length > 0,
                    provider + ": the rail needs a headline, not just a button label")
            verify(card.providerTagline.length > 0,
                    provider + ": the rail must say what it accepts")
            verify(card.providerChips.length > 0,
                    provider + ": the rail must list concrete methods")
            verify(card.Accessible.role === Accessible.RadioButton,
                    provider + ": the rail is an exclusive single choice")
        }

        // Rails differ: crypto is not the same offer as a card rail, and the
        // copy must not collapse them into three identical buttons.
        const paystack = findByObjectName(selector, "billingProvider_paystack")
        const crypto = findByObjectName(selector, "billingProvider_nowpayments")
        verify(paystack.providerTagline !== crypto.providerTagline,
                "card and crypto rails must describe different settlement paths")
        verify(crypto.providerNote.indexOf("US DOLLARS") >= 0,
                "crypto must state the billing currency")

        // Two columns on a wide lane keeps the cards readable instead of
        // stacking four full-width rows.
        compare(selector.providerColumns, 2, "wide lanes get two rail columns")
    }

    function test_no_provider_disables_checkout_with_an_honest_reason() {
        Billing.providers = []
        Billing.selectedProvider = ""
        Billing.canCheckout = false
        Billing.checkoutUnavailableReason = "No payment provider is available."
        const selector = makeLane("billing/PackageSelector.qml", root, { width: 900, height: 700 })
        verify(selector !== null)
        waitForRendering(selector)
        verify(findText(selector, "NO PAYMENT PROVIDER IS CURRENTLY AVAILABLE. CHECKOUT REMAINS DISABLED.") !== null)
        const checkout = findByObjectName(selector, "billingCheckoutButton")
        verify(checkout !== null)
        compare(checkout.enabled, false)
        compare(checkout.accessibleDescription, "No payment provider is available.")
    }

    function test_currency_hint_follows_the_server_currency() {
        Billing.currency = "NGN"
        const selector = makeLane("billing/PackageSelector.qml", root, { width: 900, height: 700 })
        verify(selector !== null)
        waitForRendering(selector)
        verify(findText(selector, "PACKAGE PRICES ARE SHOWN IN USD AND CHARGED IN NGN.") !== null)
    }

    function test_custom_package_is_selection_only_without_a_fake_checkout() {
        Billing.customPurchaseSupported = false
        Billing.customUnavailableReason = "Custom purchases are unavailable with this billing service. Choose a listed package."
        const selector = makeLane("billing/PackageSelector.qml", root, { width: 900, height: 700 })
        verify(selector !== null)
        waitForRendering(selector)
        const custom = findByObjectName(selector, "billingCustomPackageCard")
        verify(custom !== null)
        compare(custom.Accessible.description,
                "Custom purchases are unavailable with this billing service. Choose a listed package.")
        verify(findText(selector, "SELECTION ONLY; CHECKOUT IS CONTRACT-DISABLED") !== null)

        Billing.selectCustomPack()
        Billing.canCheckout = false
        Billing.checkoutUnavailableReason = "Custom purchases are unavailable with this billing service. Choose a listed package."
        waitForRendering(selector)
        const checkout = findByObjectName(selector, "billingCheckoutButton")
        verify(checkout !== null)
        compare(checkout.text, "CUSTOM CHECKOUT UNAVAILABLE")
        compare(checkout.enabled, false)
        Billing.clearCustomAmount()
    }

    function test_order_lifecycle_states_are_all_surfaced() {
        const card = makeStatusCard()
        verify(card !== null)

        setOrderState("creating", "creating")
        waitForRendering(card)
        compare(card.titleText, "CREATING PAYMENT ORDER")
        compare(card.cancelActionAvailable, false, "an order the server has not created cannot be cancelled")
        verify(findByObjectName(card, "billingVerifyOrderButton") !== null)

        setOrderState("pending", "pending")
        Billing.authorizationUrl = "http://127.0.0.1:3999/checkout/order_lane_test"
        Billing.pendingProviderRef = "ref_lane_test"
        waitForRendering(card)
        compare(card.titleText, "PAYMENT PENDING")
        compare(card.checkoutActionAvailable, true)
        verify(findByObjectName(card, "billingOpenCheckoutButton") !== null)
        verify(findByObjectName(card, "billingCancelOrderButton") !== null)

        setOrderState("returning", "pending")
        Billing.pendingDeepLink = true
        waitForRendering(card)
        compare(card.titleText, "PAYMENT RETURN RECEIVED")
        verify(findText(card, "RETURN STATE: THE NATIVE APP SUPPLIED THIS ORDER TO BILLINGMODEL. A RETURN LINK ALONE NEVER MARKS A PAYMENT AS SUCCESSFUL.") !== null)

        setOrderState("verifying", "pending")
        waitForRendering(card)
        compare(card.titleText, "VERIFYING PAYMENT")
        compare(card.stateName, "verifying")
        const verifyButton = findByObjectName(card, "billingVerifyOrderButton")
        verify(verifyButton !== null)
        compare(verifyButton.busy, true)

        setOrderState("paid", "paid")
        waitForRendering(card)
        compare(card.titleText, "PAYMENT RECEIVED")
        compare(card.cancelActionAvailable, false,
                "a provider-settled order must not offer a cancellation the server rejects")

        setOrderState("provisioning", "provisioning")
        waitForRendering(card)
        compare(card.titleText, "ADDING CREDITS")

        setOrderState("provisioned", "provisioned", false)
        waitForRendering(card)
        compare(card.titleText, "PAYMENT COMPLETE")
        compare(card.statusTone, "success")
        compare(card.successState, true)
        const doneButton = findByObjectName(card, "billingDismissOrderButton")
        verify(doneButton !== null)
        compare(doneButton.text, "DONE")
        compare(card.canVerifyVisible, undefined,
                "only the documented exports are exercised")

        setOrderState("cancelled", "cancelled", false)
        waitForRendering(card)
        compare(card.titleText, "PAYMENT CANCELLED")

        setOrderState("failed", "failed", false)
        waitForRendering(card)
        compare(card.titleText, "PAYMENT FAILED")

        setOrderState("expired", "expired", false)
        waitForRendering(card)
        compare(card.titleText, "PAYMENT EXPIRED")

        setOrderState("refunded", "refunded", false)
        waitForRendering(card)
        compare(card.titleText, "PAYMENT REFUNDED")

        setOrderState("error", "pending")
        setPaymentError("The billing service is unreachable.", "request_failed", 503, 42, false)
        waitForRendering(card)
        compare(card.titleText, "PAYMENT NEEDS ATTENTION")
        verify(findText(card, "The billing service is unreachable.") !== null)
        verify(findText(card, "ERROR CODE request_failed · HTTP 503 · OPERATION 42") !== null)

        setOrderState("idle", "", false)
        waitForRendering(card)
        compare(card.titleText, "PAYMENT UPDATE")
        Billing.clearPaymentError()
    }

    function test_crypto_provider_details_render_from_the_order() {
        const card = makeStatusCard()
        verify(card !== null)
        setOrderState("pending", "waiting")
        Billing.payAddress = "TQn9Y2khEsCJWvGJMBmXCTvdnQEVU3zKcP"
        Billing.payAmount = 20.5
        Billing.payCurrency = "usdttrc20"
        Billing.network = "TRC20"
        Billing.cryptoStatus = "confirming"
        waitForRendering(card)
        verify(findText(card, "TQn9Y2khEsCJWvGJMBmXCTvdnQEVU3zKcP") !== null)
        verify(findText(card, "20.50000000") !== null)
        verify(findText(card, "usdttrc20") !== null)
        verify(findText(card, "TRC20") !== null)
        verify(findText(card, "PROVIDER STATUS: confirming") !== null)
        verify(findByObjectName(card, "billingCopyPaymentAddressButton") !== null)
        Billing.clearCompletedOrder()
    }

    function test_payment_page_checkout_verify_and_cancel_lifecycle() {
        const page = makePage()
        verify(page !== null)
        waitForRendering(page)

        Platform.openedUrls = []
        Platform.lastError = ""
        Billing.canCheckout = true
        Billing.selectedProvider = "paystack"
        verify(page.startCheckout() !== 0)
        waitForRendering(page)

        tryVerify(function() { return Billing.paymentPending }, 1000)
        compare(Billing.orderStateName, "pending")
        compare(Billing.authorizationUrl, "https://checkout.example.test/order-qml-test")
        verify(Platform.openedUrls.indexOf("https://checkout.example.test/order-qml-test") >= 0,
                "creating an order must open the validated checkout address once")

        // A repeated automatic launch for the same order must not reopen the browser.
        page.launchCheckout(false)
        compare(Platform.openedUrls.length, 1, "the same order must not reopen checkout automatically")

        // An explicit user request reopens checkout for the same order.
        page.lastCheckoutOrderId = ""
        const reopened = page.openExternalCheckout()
        compare(reopened, true)
        compare(Platform.openedUrls.length, 2)

        page.verifyOrder()
        waitForRendering(page)
        compare(Billing.orderStateName, "provisioned")
        compare(Billing.paymentPending, false)
        let notified = false
        for (let index = 0; index < App.notifications.length; ++index) {
            if (App.notifications[index].type === "success")
                notified = true
        }
        verify(notified, "a confirmed payment must notify the user")

        // A cancelled order stays honest: cancel is only offered while pending.
        Billing.reset()
        Platform.openedUrls = []
        page.ensureOrderPolling()
        verify(page.startCheckout() !== 0)
        tryVerify(function() { return Billing.paymentPending }, 1000)
        page.cancelOrder()
        waitForRendering(page)
        compare(Billing.orderStateName, "cancelled")
        compare(Billing.paymentPending, false)
    }

    function test_browser_checkout_failure_is_reported_and_the_order_survives() {
        const page = makePage()
        verify(page !== null)
        waitForRendering(page)
        Platform.openedUrls = []
        Platform.failNextOpen = true
        Billing.canCheckout = true
        Billing.selectedProvider = "paystack"

        verify(page.startCheckout() !== 0)
        tryVerify(function() { return Billing.paymentPending }, 1000)
        compare(Platform.openedUrls.length, 0)
        compare(page.checkoutError.length > 0, true,
                "a failed browser launch must surface the platform reason")
        compare(Billing.paymentPending, true, "the order must remain payable after a browser failure")
        verify(findByObjectName(page, "billingOpenCheckoutButton") !== null)

        Platform.failNextOpen = false
        page.lastCheckoutOrderId = ""
        compare(page.openExternalCheckout(), true)
        compare(page.checkoutError, "")
        Billing.reset()
        Platform.openedUrls = []
    }

    function test_payment_return_deep_link_handling() {
        const page = makePage()
        verify(page !== null)
        waitForRendering(page)

        verify(page.handlePaymentReturn("order_return_1", ""))
        compare(Billing.pendingOrderId, "order_return_1")
        compare(Billing.pendingDeepLink, true)
        compare(Billing.orderStateName, "returning",
                "a return link must never mark the order paid on its own")
        verify(Billing.paymentPending)
        waitForRendering(page)
        verify(findShownText(page, "RETURN STATE: THE NATIVE APP SUPPLIED THIS ORDER TO BILLINGMODEL. A RETURN LINK ALONE NEVER MARKS A PAYMENT AS SUCCESSFUL.") !== null)

        Billing.clearCompletedOrder()
        verify(page.handlePaymentReturn("order_return_2", "ref_return_2"))
        compare(Billing.pendingOrderId, "order_return_2")
        compare(Billing.orderStateName, "provisioned",
                "the server decision, not the link, settles the order")

        verify(!page.handlePaymentReturn("not a valid order", ""),
                "a malformed return link must be rejected")
        verify(!page.handlePaymentReturn("order_other", ""),
                "a return link for a different order must be rejected")
        compare(Billing.pendingOrderId, "order_return_2")
        Billing.reset()
    }

    function test_restored_pending_order_is_disclosed() {
        const page = makePage()
        verify(page !== null)
        waitForRendering(page)
        Billing.currentOrderId = "order_restored"
        Billing.pendingOrderId = "order_restored"
        Billing.orderStateName = "pending"
        Billing.paymentPending = true
        Billing.pendingOrderRestored = true
        waitForRendering(page)
        verify(findShownText(page, "THIS PENDING ORDER WAS RESTORED FROM THIS DEVICE. VERIFY ITS CURRENT SERVER STATE BEFORE PAYING AGAIN.") !== null)
        Billing.reset()
    }

    function test_contract_limits_are_honest_and_offer_no_fake_action() {
        const card = makeLane("billing/ContractLimitsCard.qml", root, { width: 900, height: 600 })
        verify(card !== null)
        waitForRendering(card)
        compare(card.limitations.length, 4)
        compare(card.limitations[0].title, "AUTOMATIC TOP-UP")
        compare(card.limitations[0].reason, Billing.autoTopUpUnavailableReason)
        compare(card.limitations[0].visible, true)
        compare(card.limitations[1].title, "HOSTED INVOICES")
        compare(card.limitations[1].visible, true)
        compare(card.limitations[2].title, "HOSTED BILLING PORTAL")
        compare(card.limitations[2].reason, Billing.billingPortalUnavailableReason)
        compare(card.limitations[3].title, "SELF-SERVICE REFUNDS")
        compare(card.limitations[3].reason, Billing.refundsUnavailableReason)
        verify(findText(card, "CONTRACT DISABLED") !== null)

        const page = makePage()
        verify(page !== null)
        waitForRendering(page)
        const buttons = allButtons(page)
        const banned = ["refund", "invoice", "portal", "auto top-up", "automatic top-up", "receipt"]
        for (let index = 0; index < buttons.length; ++index) {
            const label = String(buttons[index].text || "") + " " + String(buttons[index].accessibleName || "")
            const lowered = label.toLowerCase()
            for (let term = 0; term < banned.length; ++term) {
                verify(lowered.indexOf(banned[term]) < 0,
                        "the billing page must not expose an unsupported control: " + label)
            }
        }
    }

    function test_packages_error_empty_and_loading_states() {
        const selector = makeLane("billing/PackageSelector.qml", root, { width: 900, height: 700 })
        verify(selector !== null)

        Billing.packagesLoading = true
        Billing.packagesLoaded = false
        waitForRendering(selector)
        let busy = null
        walk(selector, function(entry) {
            if (busy === null && entry.running !== undefined && entry.visible === true && entry.text === "LOADING CREDIT PACKAGES")
                busy = entry
        })
        verify(busy !== null, "package loading must be announced")
        compare(busy.running, true)

        Billing.packagesLoading = false
        Billing.packagesLoaded = true
        Billing.packagesError = "The package request timed out."
        waitForRendering(selector)
        verify(findText(selector, "CREDIT PACKAGES COULD NOT BE LOADED") !== null)
        verify(findText(selector, "The package request timed out.") !== null)
        const retry = findButtonByName(selector, "TRY AGAIN")
        verify(retry !== null, "a failed package load must offer a retry")
        mouseClick(retry)
        compare(Billing.packagesError, "", "the retry must re-request the catalog")

        Billing.packagesError = ""
        Billing.packages = []
        waitForRendering(selector)
        verify(findText(selector, "NO CREDIT PACKAGES ARE AVAILABLE") !== null)
        verify(findText(selector, "THE BILLING SERVICE DID NOT RETURN ANY PACKAGES. CUSTOM CHECKOUT IS UNAVAILABLE, SO NO PURCHASE CAN BE STARTED.") !== null)
        const reload = findButtonByName(selector, "CHECK AGAIN")
        verify(reload !== null)
        mouseClick(reload)
        compare(Billing.packagesLoaded, true)
    }

    function test_balance_error_and_estimated_time_states() {
        App.billingCreditsPerSecond = 0.0
        const card = makeLane("billing/BalanceCard.qml", root, { width: 900, height: 500 })
        verify(card !== null)
        waitForRendering(card)
        verify(findText(card, "120") !== null)
        compare(card.remainingText, "", "without a published rate no estimate is shown")

        App.billingCreditsPerSecond = 2.0
        waitForRendering(card)
        compare(card.remainingText, "ABOUT 1 MIN OF GENERATION REMAINING")
        verify(findText(card, "ABOUT 1 MIN OF GENERATION REMAINING") !== null)

        Billing.balanceError = "The balance request failed."
        waitForRendering(card)
        verify(findText(card, "BALANCE UNAVAILABLE") !== null)
        verify(findText(card, "The balance request failed.") !== null)
        const retry = findButtonByName(card, "TRY AGAIN")
        verify(retry !== null)
        mouseClick(retry)
        compare(Billing.balanceError, "")

        App.billingCreditsPerSecond = 0.0
    }

    function test_transaction_history_ledger_states() {
        const card = makeLane("billing/TransactionHistory.qml", root, { width: 900, height: 600 })
        verify(card !== null)
        Billing.transactions = []
        Billing.ledgerLoaded = true
        waitForRendering(card)
        verify(findText(card, "NO TRANSACTIONS FOUND") !== null)

        Billing.ledgerError = "The ledger request timed out."
        waitForRendering(card)
        verify(findText(card, "TRANSACTION HISTORY COULD NOT BE LOADED") !== null)

        Billing.ledgerError = ""
        Billing.transactions = [
            { id: "l1", delta: -12, kind: "generation", note: "Generation", ref_id: "sess_1", balance_after: 88, created_at: "2026-12-01T10:20:00Z" },
            { id: "l2", delta: 300, kind: "purchase", note: "Credit purchase", ref_id: "order_9", balance_after: 388, created_at: "2026-12-02T11:00:00Z" },
            { id: "l3", delta: 25, kind: "signup_bonus", note: "", ref_id: "", balance_after: null, created_at: "" }
        ]
        Billing.transactionCount = 3
        waitForRendering(card)
        verify(findText(card, "Generation") !== null)
        verify(findText(card, "Credit purchase") !== null)
        verify(findText(card, "−12") !== null)
        verify(findText(card, "+300") !== null)
        verify(findText(card, "BALANCE 88") !== null)
        verify(findText(card, "SIGN-UP BONUS") !== null, "an entry without a note falls back to the ledger kind")
        const reference = findByObjectName(card, "billingTransactionReference_l1")
        verify(reference === null, "references are plain text, not invented controls")

        let row = null
        walk(card, function(entry) {
            if (row === null && entry.Accessible !== undefined && entry.Accessible.name === "Credit purchase")
                row = entry
        })
        verify(row !== null)
        verify(root.effectivelyVisible(row), "the ledger row must be rendered")
        verify(row.Accessible.description.indexOf("CREDITS") >= 0,
                "the row must describe its change: " + row.Accessible.description)
        compare(card.formatDate("2026-12-01T10:20:00Z").indexOf("DATE UNAVAILABLE"), -1)
        compare(card.formatDate(""), "DATE UNAVAILABLE")
    }

    function test_payment_error_offers_retry_only_when_the_request_is_retryable() {
        const card = makeStatusCard()
        verify(card !== null)
        setOrderState("error", "pending")
        setPaymentError("The billing service timed out.", "request_failed", 408, 7, false)
        waitForRendering(card)
        const offered = findButtonByName(card, "TRY AGAIN")
        verify(offered === null || !root.effectivelyVisible(offered),
                "a non-retryable error must not offer a retry")

        setPaymentError("The billing service timed out.", "request_failed", 408, 7, true)
        waitForRendering(card)
        const retry = findButtonByName(card, "TRY AGAIN")
        verify(retry !== null, "a retryable payment error must offer a retry")
        const spy = createTemporaryObject(spyComponent, root, { target: card, signalName: "retryRequested" })
        verify(spy !== null)
        mouseClick(retry)
        compare(spy.count, 1)
        Billing.clearPaymentError()
    }

    function test_add_credits_dialog_context_focus_and_contract() {
        const host = createTemporaryObject(windowHostComponent, null, {
            minimumWidth: 0, minimumHeight: 0, width: 1024, height: 768
        })
        verify(host !== null)
        if (host === null)
            return
        waitForRendering(host.contentItem)

        App.openDialog("add-credits", { message: "Top up to keep generating." })
        const dialog = makeLane("billing/AddCreditsDialog.qml", host.contentItem)
        verify(dialog !== null)
        if (dialog === null) {
            host.destroy()
            return
        }
        tryVerify(function() { return dialog.opened }, 2000)
        waitForRendering(host.contentItem)
        compare(dialog.contextMessage, "Top up to keep generating.")
        compare(dialog.title, "ADD CREDITS")

        const close = findByObjectName(dialog.contentItem, "addCreditsCloseButton")
        verify(close !== null)
        verify(close.width >= Metrics.desktopTargetMin && close.height >= Metrics.desktopTargetMin,
                "the dialog close control must stay a usable target")

        Platform.mobile = true
        waitForRendering(host.contentItem)
        const touchClose = findByObjectName(dialog.contentItem, "addCreditsCloseButton")
        verify(touchClose !== null)
        verify(touchClose.width >= Metrics.minimumTouchTarget
                && touchClose.height >= Metrics.minimumTouchTarget,
                "the dialog close control must reach the touch minimum on mobile")
        Platform.mobile = false
        verify(findText(dialog.contentItem, "Top up to keep generating.") !== null)
        verify(findByObjectName(dialog.contentItem, "billingPackageSelector") !== null,
                "the dialog must render the server-provided package selector")
        verify(findByObjectName(dialog.contentItem, "billingPaymentStatus") !== null,
                "the dialog must render the shared payment status card")

        const retrySpy = createTemporaryObject(spyComponent, root, {
            target: findByObjectName(dialog.contentItem, "billingPaymentStatus"),
            signalName: "retryRequested"
        })
        verify(retrySpy !== null)

        App.closeDialog("add-credits")
        tryVerify(function() { return !dialog.opened }, 2000)
        host.destroy()
    }

    function test_keyboard_navigation_and_focus_order() {
        Billing.packages = root.serverPackages
        const selector = makeLane("billing/PackageSelector.qml", root, { width: 900, height: 700 })
        verify(selector !== null)
        waitForRendering(selector)

        const studio = findByObjectName(selector, "billingPackageCard_mid")
        const basic = findByObjectName(selector, "billingPackageCard_basic")
        verify(studio !== null && basic !== null)
        compare(studio.focusPolicy, Qt.StrongFocus)
        studio.forceActiveFocus()
        tryVerify(function() { return studio.activeFocus }, 1000)
        keyClick(Qt.Key_Space)
        compare(Billing.selectedPackageKey, "mid", "space must select the focused package")
        basic.forceActiveFocus()
        tryVerify(function() { return basic.activeFocus }, 1000)
        keyClick(Qt.Key_Return)
        compare(Billing.selectedPackageKey, "basic", "return must select the focused package")

        const provider = findByObjectName(selector, "billingProvider_nowpayments")
        verify(provider !== null)
        provider.forceActiveFocus()
        tryVerify(function() { return provider.activeFocus }, 1000)
        keyClick(Qt.Key_Return)
        compare(Billing.selectedProvider, "nowpayments")

        Billing.selectCustomPack()
        waitForRendering(selector)
        const field = findByObjectName(selector, "billingCustomAmountField")
        verify(field !== null)
        field.forceActiveFocus()
        tryVerify(function() { return field.activeFocus }, 1000)
        keyClick(Qt.Key_6)
        keyClick(Qt.Key_0)
        keyClick(Qt.Key_0)
        compare(field.text, "600")
        compare(Billing.customAmountUsd, 600)

        const page = makePage()
        verify(page !== null)
        waitForRendering(page)
        const heading = findText(page, "BILLING")
        verify(heading !== null)
        compare(heading.Accessible.role, Accessible.Heading)
        page.focusPage()
        tryVerify(function() { return heading.activeFocus }, 1000)
        Billing.clearCustomAmount()
    }

    function test_lane_sources_are_motion_free_and_token_only() {
        const violations = []
        for (let index = 0; index < root.laneSources.length; ++index) {
            const source = root.laneSources[index]
            const result = readDocument(Qt.resolvedUrl("../../qml/" + source))
            compare(result.status, 2, source + " is unreadable")
            if (result.status !== 2)
                continue
            const lines = withoutComments(result.text).split(/\r?\n/)
            for (let line = 0; line < lines.length; ++line) {
                const text = lines[line]
                if (root.motionExpression().test(text))
                    violations.push(source + ": motion element")
                if (/#[0-9a-fA-F]{3,8}\b/.test(text))
                    violations.push(source + ": hex color literal")
                if (/"transparent"/.test(text))
                    violations.push(source + ": literal transparent color")
                if (/Qt\.(?:rgba|hsla|hsb)\s*\(\s*[0-9.]/.test(text))
                    violations.push(source + ": numeric color function")
                if (/\b(?:radius|cornerRadius|topLeftRadius|topRightRadius|bottomLeftRadius|bottomRightRadius)\s*:\s*-?[0-9]/.test(text))
                    violations.push(source + ": numeric radius literal")
                if (/(?:^|[^\w.])z\s*:\s*-?[0-9]/.test(text))
                    violations.push(source + ": numeric z literal")
                if (/\b(?:spacing|padding|margins|leftMargin|rightMargin|topMargin|bottomMargin|pixelSize|letterSpacing)\s*:\s*-?[0-9]/.test(text))
                    violations.push(source + ": numeric geometry literal")
                if (/(?:^|[^\w.])width\s*:\s*-?[0-9]/.test(text) && text.indexOf("Metrics.") < 0)
                    violations.push(source + ": numeric width literal")
            }
            verify(result.text.indexOf("qsTr(") >= 0, source + " must translate its user-visible strings")
        }
        compare(violations, [])
    }

    function test_package_card_prices_follow_the_payload_after_a_catalog_swap() {
        const card = makeLane("billing/PackageCard.qml", root, {
            width: 320, height: 320,
            packageData: { key: "solo", name: "Nova", credits: 1250, price_usd: 12.5, price_ngn_kobo: 18750, popular: false }
        })
        verify(card !== null)
        waitForRendering(card)
        verify(findText(card, "1,250 CREDITS") !== null)
        verify(findText(card, "12.50 USD") !== null)
        verify(findText(card, "187.50 NGN") !== null)
        card.packageData = { key: "duo", name: "Twin", credits: 2, price_usd: 0.5, price_ngn_kobo: 750, popular: true }
        waitForRendering(card)
        verify(findText(card, "2 CREDITS") !== null)
        verify(findText(card, "0.50 USD") !== null)
        verify(findText(card, "Twin") !== null)
        verify(findText(card, "1,250 CREDITS") === null)
        compare(card.objectName, "billingPackageCard_duo")
    }

    function test_billing_model_publishes_the_reference_credit_thresholds() {
        const header = readDocument(Qt.resolvedUrl("../../src/models/BillingModel.h"))
        compare(header.status, 2, "BillingModel.h is unreadable")
        verify(header.text.indexOf(
            "Q_PROPERTY(int lowCreditThreshold READ lowCreditThreshold NOTIFY creditThresholdsChanged)") >= 0,
            "BillingModel must expose a lowCreditThreshold property")
        verify(header.text.indexOf(
            "Q_PROPERTY(int criticalCreditThreshold READ criticalCreditThreshold NOTIFY creditThresholdsChanged)") >= 0,
            "BillingModel must expose a criticalCreditThreshold property")
        verify(header.text.indexOf("int m_lowCreditThreshold = 600;") >= 0,
            "the low threshold must default to the reference value 600")
        verify(header.text.indexOf("int m_criticalCreditThreshold = 120;") >= 0,
            "the critical threshold must default to the reference value 120")
        const source = readDocument(Qt.resolvedUrl("../../src/models/BillingModel.cpp"))
        compare(source.status, 2, "BillingModel.cpp is unreadable")
        verify(source.text.indexOf("int BillingModel::lowCreditThreshold() const") >= 0)
        verify(source.text.indexOf("int BillingModel::criticalCreditThreshold() const") >= 0)
    }

    function test_balance_card_colors_the_total_by_the_credit_thresholds() {
        const card = makeLane("billing/BalanceCard.qml", root, {
            width: 900, height: 500,
            lowCreditThreshold: 600,
            criticalCreditThreshold: 120
        })
        verify(card !== null)
        waitForRendering(card)
        const total = findByObjectName(card, "billingTotalValue")
        const nudge = findByObjectName(card, "billingOutOfCreditsNudge")
        verify(total !== null, "the balance card must expose its total text")
        verify(nudge !== null, "the balance card must expose its out-of-credits nudge")

        Billing.balanceLoaded = true
        Billing.totalCredits = 1000
        waitForRendering(card)
        compare(total.color, Colors.foreground)
        compare(nudge.visible, false)

        Billing.totalCredits = 500
        waitForRendering(card)
        compare(total.color, Colors.statusWarning, "below the low threshold the total warns")
        compare(nudge.visible, false)

        Billing.totalCredits = 120
        waitForRendering(card)
        compare(total.color, Colors.statusError, "at the critical threshold the total is an error")
        compare(nudge.visible, false)

        Billing.totalCredits = 0
        waitForRendering(card)
        compare(total.color, Colors.statusError)
        compare(nudge.visible, true, "at zero the out-of-credits nudge is shown")
        verify(nudge.text.indexOf("YOU'RE OUT OF CREDITS") === 0, nudge.text)
        compare(nudge.color, Colors.statusWarning)

        Billing.totalCredits = 120
        waitForRendering(card)
        compare(nudge.visible, false)
    }

    function test_credit_balance_colors_and_nudges_at_the_credit_thresholds() {
        const component = Qt.createComponent(Qt.resolvedUrl("../../qml/components/CreditBalance.qml"))
        compare(component.status, Component.Ready, String(component.errorString()))
        const balance = createTemporaryObject(component, root, {
            credits: 1000,
            lowCreditThreshold: 600,
            criticalCreditThreshold: 120
        })
        verify(balance !== null)
        waitForRendering(balance)
        const value = findByObjectName(balance, "creditBalanceValue")
        verify(value !== null, "the credit balance must expose its value text")

        balance.credits = 1000
        compare(value.color, Colors.foreground)
        compare(value.text, "1,000")

        balance.credits = 500
        compare(value.color, Colors.statusWarning, "below the low threshold the value warns")
        compare(value.text, "500")
        compare(balance.outOfCredits, false)

        balance.credits = 120
        compare(value.color, Colors.statusError, "at the critical threshold the value is an error")
        compare(balance.outOfCredits, false)

        balance.credits = 0
        compare(value.color, Colors.statusError)
        compare(balance.outOfCredits, true)
        verify(value.text.indexOf("YOU'RE OUT OF CREDITS") === 0, value.text)
        balance.destroy()
    }
}