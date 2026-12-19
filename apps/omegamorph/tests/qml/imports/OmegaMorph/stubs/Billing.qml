pragma Singleton
import QtQuick

QtObject {
    property real creditBalance: 100
    property real bonusBalance: 20
    property real totalCredits: 120
    property real balance: totalCredits
    // Reference defaults (apps/livemorph/qml/constants/Constants.qml) until the
    // bootstrap payload supplies the server values.
    property int lowCreditThreshold: 600
    property int criticalCreditThreshold: 120
    property string plan: "creator"
    property bool balanceLoaded: true
    property bool balanceLoading: false
    property string balanceError: ""

    property var packages: [
        { key: "starter", name: "Starter", credits: 100, price_usd: 10, price_ngn_kobo: 150000, popular: true },
        { key: "pro", name: "Pro", credits: 500, price_usd: 40, price_ngn_kobo: 600000, popular: false }
    ]
    property var providers: ["paystack", "nowpayments"]
    property string selectedPackageKey: "starter"
    property string selectedProvider: "paystack"
    property string provider: selectedProvider
    property string currency: "USD"
    property var selectedPackage: packages.length > 0 ? packages[0] : ({})
    property bool packagesLoaded: true
    property bool packagesLoading: false
    property string packagesError: ""
    property bool customSelected: false
    property real customAmountUsd: 0
    property int customMinUsd: 501
    property int customMaxUsd: 5000
    property bool customAmountValid: false
    property string customAmountError: ""
    property string customAmountHint: "Custom purchases are unavailable"
    property bool customPurchaseSupported: false
    property string customUnavailableReason: "Custom purchases are unavailable with the current billing service"
    property bool canCheckout: true
    property string checkoutUnavailableReason: ""

    property var ledgerEntries: []
    property var transactions: []
    property int transactionCount: 0
    property bool ledgerLoaded: true
    property bool ledgerLoading: false
    property string ledgerError: ""
    property bool refreshing: false

    property string orderStateName: "idle"
    property string orderStatus: ""
    property var activeOrder: ({})
    property var currentOrder: activeOrder
    property string currentOrderId: ""
    property string pendingOrderId: ""
    property string pendingProviderRef: ""
    property var pendingOrder: ({})
    property bool pendingOrderRestored: false
    property bool pendingDeepLink: false
    property bool paymentPending: false
    property bool orderBusy: false
    property bool canVerify: false
    property bool canCancel: false
    property string authorizationUrl: ""
    property string payAddress: ""
    property real payAmount: 0
    property string payCurrency: ""
    property string network: ""
    property string cryptoStatus: ""

    property bool polling: false
    property bool pollInFlight: false
    property int pollCount: 0
    property int maxPollAttempts: 36
    property int nextPollDelayMs: 0
    property bool pollExhausted: false

    property string paymentError: ""
    property string errorMessage: paymentError
    property string paymentErrorCode: ""
    property int paymentErrorStatus: 0
    property int paymentErrorOperationId: 0
    property bool paymentErrorRetryable: false
    // Derived like BillingModel::hasPaymentError so tests can render the
    // payment-error surface by setting the error fields alone.
    readonly property bool hasPaymentError: paymentError.length > 0 || paymentErrorCode.length > 0
    property var paymentErrorDetails: ({})

    property bool autoTopUpSupported: false
    property bool refundsSupported: false
    property bool billingPortalSupported: false
    property bool receiptsSupported: false
    property string autoTopUpUnavailableReason: "Automatic top-up is not supported by the billing service"
    property string refundsUnavailableReason: "Refunds are not supported by the billing service"
    property string billingPortalUnavailableReason: "A billing portal is not available"
    property int nextOperation: 0

    signal selectionChanged()
    signal customAmountChanged()
    signal checkoutStateChanged()
    signal ledgerChanged()
    signal refreshStateChanged()
    signal orderStateChanged()
    signal orderChanged()
    signal pollPolicyChanged()
    signal loadErrorOccurred(string resource, var error)
    signal paymentErrorOccurred(var error)
    signal orderCreated(var order)
    signal orderUpdated(var order)
    signal orderProvisioned(var order)
    signal orderCancelled(var order)
    signal orderFailed(var order)
    signal checkoutRequested(string authorizationUrl)
    signal paymentReturnHandled(string orderId)
    signal pollingExhausted(string orderId)

    function operation() {
        ++nextOperation
        return nextOperation
    }

    function refreshBalance() {
        balanceLoaded = true
        balanceLoading = false
        balanceError = ""
        balanceChanged()
        return operation()
    }

    function refreshPackages() {
        packagesLoaded = true
        packagesLoading = false
        packagesError = ""
        packagesChanged()
        return operation()
    }

    function refreshLedger() {
        ledgerLoaded = true
        ledgerLoading = false
        ledgerError = ""
        ledgerChanged()
        return operation()
    }

    function refreshAll() {
        refreshBalance()
        refreshPackages()
        refreshLedger()
        return operation()
    }

    function refresh() {
        return refreshAll()
    }

    function selectPackage(packageKey) {
        selectedPackageKey = String(packageKey)
        customSelected = selectedPackageKey === "custom"
        for (let index = 0; index < packages.length; ++index) {
            if (packages[index].key === selectedPackageKey)
                selectedPackage = packages[index]
        }
        selectionChanged()
    }

    function selectCustomPack() {
        customSelected = true
        selectedPackageKey = "custom"
        selectionChanged()
    }

    function selectCustomPackage(amountUsd) {
        selectCustomPack()
        setCustomAmountUsd(amountUsd)
    }

    function setCustomAmountUsd(amountUsd) {
        customAmountUsd = Number(amountUsd)
        customAmountValid = customPurchaseSupported && customAmountUsd >= customMinUsd && customAmountUsd <= customMaxUsd
        customAmountError = customPurchaseSupported && !customAmountValid ? "Amount is outside the supported range" : ""
        customAmountChanged()
    }

    function setCustomAmountText(text) {
        const value = Number(String(text).trim())
        setCustomAmountUsd(isFinite(value) ? value : 0)
        return customAmountValid
    }

    function clearCustomAmount() {
        setCustomAmountUsd(0)
    }

    function setSelectedProvider(value) {
        selectedProvider = String(value)
        selectedProviderChanged()
    }

    function setProvider(value) {
        setSelectedProvider(value)
    }

    // Flutterwave v4 card rail (plaintext fields over TLS; the backend
    // encrypts server-side — no key material ships in this app). The stub
    // mirrors the real BillingModel contract: a validate-and-normalize call
    // returning {ok, card|error}.
    function validateFlutterwaveCard(cardNumber, expiryMonth, expiryYear, cvv) {
        const digits = String(cardNumber).replace(/[^0-9]/g, "")
        const month = String(expiryMonth).replace(/[^0-9]/g, "")
        const year = String(expiryYear).replace(/[^0-9]/g, "")
        const code = String(cvv).replace(/[^0-9]/g, "")
        if (digits.length < 12 || month.length < 1 || year.length < 2 || code.length < 3)
            return { ok: false, error: "card_number" }
        let yy = year
        if (yy.length === 4 && yy.startsWith("20"))
            yy = yy.slice(2)
        return {
            ok: true,
            card: {
                card_number: digits,
                expiry_month: month.padStart(2, "0"),
                expiry_year: yy,
                cvv: code
            }
        }
    }

    function createOrder() {
        if (paymentPending || orderBusy || !canCheckout)
            return false
        currentOrderId = "order-qml-test"
        pendingOrderId = currentOrderId
        pendingProviderRef = "ref-qml-test"
        orderStateName = "pending"
        orderStatus = "pending"
        paymentPending = true
        orderBusy = false
        canVerify = true
        canCancel = true
        authorizationUrl = selectedProvider === "paystack" ? "https://checkout.example.test/order-qml-test" : ""
        payAddress = selectedProvider === "nowpayments" ? "qml-test-usdt-address" : ""
        payAmount = selectedProvider === "nowpayments" ? 10 : 0
        payCurrency = selectedProvider === "nowpayments" ? "usdttrc20" : ""
        network = selectedProvider === "nowpayments" ? "TRC20" : ""
        cryptoStatus = selectedProvider === "nowpayments" ? "waiting" : ""
        activeOrder = { order_id: currentOrderId, status: orderStatus, reference: pendingProviderRef }
        orderCreated(activeOrder)
        orderStateChanged()
        orderChanged()
        pendingOrderChanged()
        return true
    }

    function checkout() {
        return createOrder()
    }

    function verifyOrder(orderId, reference) {
        if (!paymentPending)
            return false
        orderStateName = "provisioned"
        orderStatus = "provisioned"
        paymentPending = false
        orderBusy = false
        canVerify = false
        canCancel = false
        polling = false
        pollInFlight = false
        activeOrder = { order_id: currentOrderId, status: orderStatus, provisioned: true }
        creditBalance += 100
        totalCredits = creditBalance + bonusBalance
        orderProvisioned(activeOrder)
        orderStateChanged()
        orderChanged()
        balanceChanged()
        return true
    }

    function verifyPaymentOrder(orderId, reference) {
        return verifyOrder(orderId, reference)
    }

    function fetchOrderStatus(orderId) {
        return true
    }

    function refreshOrderStatus(orderId) {
        return fetchOrderStatus(orderId)
    }

    function cancelOrder(orderId) {
        if (!paymentPending)
            return false
        orderStateName = "cancelled"
        orderStatus = "cancelled"
        paymentPending = false
        canVerify = false
        canCancel = false
        polling = false
        pollInFlight = false
        orderCancelled(activeOrder)
        orderStateChanged()
        orderChanged()
        return true
    }

    function cancelPaymentOrder(orderId) {
        return cancelOrder(orderId)
    }

    function validOrderId(orderId) {
        return /^[A-Za-z0-9_-]{1,128}$/.test(String(orderId).trim())
    }

    function validProviderReference(reference) {
        return /^[A-Za-z0-9_-]{1,256}$/.test(String(reference).trim())
    }

    function handleDeepLink(orderIdOrUrl, reference) {
        let id = String(orderIdOrUrl).trim()
        let ref = String(reference === undefined ? "" : reference).trim()
        if (/^omegamorph:/i.test(id)) {
            const match = /^omegamorph:(?:\/\/payment\/|\/payment\/)([^/?#]+)(?:\?([^#]*))?$/i.exec(id)
            if (!match)
                return false
            id = match[1]
            if (ref.length === 0 && match[2] !== undefined) {
                const parts = match[2].split("&")
                for (const part of parts) {
                    const pieces = part.split("=")
                    if (pieces.length === 2 && (pieces[0] === "reference" || pieces[0] === "trxref")) {
                        try {
                            ref = decodeURIComponent(pieces[1]).trim()
                        } catch (error) {
                            return false
                        }
                        break
                    }
                }
            }
        }
        if (!validOrderId(id) || (pendingOrderId.length > 0 && pendingOrderId !== id))
            return false
        if (!validProviderReference(ref))
            ref = ""
        if (pendingOrderId.length === 0)
            clearCompletedOrder()
        pendingOrderId = id
        currentOrderId = id
        pendingProviderRef = ref
        pendingDeepLink = true
        paymentPending = true
        orderStateName = "returning"
        canVerify = true
        canCancel = true
        pendingOrderChanged()
        orderStateChanged()
        paymentReturnHandled(id)
        if (orderBusy)
            return true
        return ref.length === 0 ? fetchOrderStatus(id) : verifyOrder(id, ref)
    }

    function handlePaymentReturn(orderIdOrUrl, reference) {
        return handleDeepLink(orderIdOrUrl, reference)
    }

    function resumePendingOrder() {
        return paymentPending
    }

    function clearCompletedOrder() {
        orderStateName = "idle"
        orderStatus = ""
        activeOrder = ({})
        currentOrderId = ""
        pendingOrderId = ""
        pendingProviderRef = ""
        pendingDeepLink = false
        pendingOrderRestored = false
        pendingOrder = ({})
        paymentPending = false
        orderBusy = false
        canVerify = false
        canCancel = false
        authorizationUrl = ""
        payAddress = ""
        payAmount = 0
        payCurrency = ""
        network = ""
        cryptoStatus = ""
        orderStateChanged()
        orderChanged()
        pendingOrderChanged()
    }

    function startPolling() {
        if (!paymentPending)
            return false
        polling = true
        pollExhausted = false
        pollingChanged()
        return true
    }

    function stopPolling() {
        polling = false
        pollInFlight = false
        pollingChanged()
    }

    function pollNow() {
        if (!paymentPending || pollInFlight)
            return false
        ++pollCount
        pollCountChanged()
        return true
    }

    function setMaxPollAttempts(attempts) {
        maxPollAttempts = Math.max(1, Number(attempts))
        pollPolicyChanged()
    }

    function applyBalanceUpdate(snapshot) {
        creditBalance = Number(snapshot.credit_balance !== undefined ? snapshot.credit_balance : snapshot.total)
        bonusBalance = Number(snapshot.bonus_balance || 0)
        totalCredits = Number(snapshot.total !== undefined ? snapshot.total : creditBalance + bonusBalance)
        balanceLoaded = true
        balanceChanged()
        return true
    }

    function applyPackages(catalog) {
        if (catalog.packages !== undefined)
            packages = catalog.packages
        if (catalog.providers !== undefined)
            providers = catalog.providers
        if (catalog.currency !== undefined)
            currency = catalog.currency
        packagesLoaded = true
        packagesChanged()
        return true
    }

    function applyLedger(entries) {
        ledgerEntries = entries
        transactions = entries
        transactionCount = entries.length
        ledgerLoaded = true
        ledgerChanged()
        transactionsChanged()
        return true
    }

    function clearPaymentError() {
        paymentError = ""
        paymentErrorCode = ""
        paymentErrorStatus = 0
        paymentErrorOperationId = 0
        paymentErrorRetryable = false

        paymentErrorDetails = ({})
        paymentErrorChanged()
    }

    function reset() {
        stopPolling()
        clearCompletedOrder()
        clearPaymentError()
    }

    function shutdown() {
        reset()
    }
}
