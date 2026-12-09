pragma Singleton
import QtQuick

// Test-local navigation/controller contract. Keep the Stage 4 tenant, model
// selection, and deep-link surface aligned with AppController; no network or
// operating-system URL handler is used by these tests.
QtObject {
    id: root

    property string currentRoute: "/"
    // Mirrors AppController::authenticated, which is synced from AuthSession.
    property bool authenticated: Auth.authenticated
    property string currentModel: ""
    property alias selectedModel: root.currentModel
    property string currentVersion: "lucy-2.6"
    property alias selectedVersion: root.currentVersion
    property string currentSurface: "realtime"
    property alias selectedSurface: root.currentSurface
    property string generationSurface: "realtime"
    readonly property string selectedModelKey: currentRoute.indexOf("/models/") === 0 && currentVersion.length > 0
            ? currentVersion + "|" + generationSurface : ""
    property bool sidebarCollapsed: false
    property bool mobileSidebarOpen: false
    property string activeDialog: ""
    property var dialogData: null
    property var dialogStack: []
    property var navigatedRoutes: []
    property var openedDialogs: []
    property var notifications: []
    property int escapeRequests: 0
    property bool tenantValidated: false
    property var allowedModelIds: []
    property double billingCreditsPerSecond: 0.0
    property double billingHdMultiplier: 0.0
    property var deepLinkSchemes: ["omegamorph"]
    property bool updateAvailable: false
    property string updateVersion: ""
    property string updateUrl: ""
    property string appVersion: "1.0.0"
    property int windowWidth: 1280
    property int windowHeight: 800
property bool canGoBack: false
    property bool canGoForward: false
    function goBack() { stubbedNavigations += 1 }
    function goForward() { stubbedNavigations += 1 }
    property int stubbedNavigations: 0
    property int setCurrentSurfaceCalls: 0
    property int setCurrentVersionCalls: 0
property bool maintenanceMode: false
    property string maintenanceMessage: ""
    property string maintenanceUntil: ""
    property string pendingRoute: ""
    property int quitCalls: 0
    property var lastDialogData: null

    signal navigated(string route)
    signal escapeRequested()
    signal notification(string message, string type)
    signal dialogClosed(string id)
    signal paymentReturnRequested(string orderId, string reference)
    signal quitRequested()

    function navigateTo(route) {
        const raw = String(route)
        navigatedRoutes.push(raw)
        const queryStart = raw.indexOf("?")
        const fragmentStart = raw.indexOf("#")
        let destination = raw
        if (queryStart >= 0)
            destination = raw.substring(0, queryStart)
        if (fragmentStart >= 0)
            destination = destination.substring(0, fragmentStart)
        currentRoute = destination
        if (destination.indexOf("/models/") === 0) {
            currentModel = destination.substring("/models/".length)
            const query = queryStart >= 0 ? raw.substring(queryStart + 1) : ""
            const params = query.length > 0 ? query.split("&") : []
            for (let index = 0; index < params.length; ++index) {
                const pair = params[index].split("=")
                const key = pair.length > 0 ? pair[0] : ""
                const value = pair.length > 1 ? pair[1] : ""
                if (key === "tab" || key === "surface") {
                    const normalized = normalizeSurface(value)
                    if (normalized.length > 0)
                        currentSurface = normalized
                }
            }
        } else if (destination !== "/model-workspace") {
            currentModel = ""
        }
        navigated(destination)
    }

    function goHome() {
        navigateTo("/")
    }

    function openStudio() {
        navigateTo("/studio")
    }

    function openModel(modelId) {
        const selection = resolveModelSelection(modelId)
        if (selection.family.length === 0) {
            notify("The requested model version is not available", "warning")
            return
        }
        currentVersion = selection.version
        currentSurface = selection.surface.length > 0 ? selection.surface : "realtime"
        generationSurface = currentSurface
        navigateTo("/models/" + selection.family)
    }

    function setCurrentModel(modelId) {
        openModel(modelId)
    }

    function openUsage() {
        navigateTo("/usage")
    }

    function openAccessKeys() {
        navigateTo("/api-keys")
    }

    function openBilling() {
        navigateTo("/billing")
    }

    function openAuth() {
        navigateTo("/auth")
    }

    function openDialog(id, data) {
        const dialogId = String(id === undefined || id === null ? "" : id).trim()
        if (dialogId.length === 0 || dialogId.length > 80)
            return
        const nextStack = []
        for (let index = 0; index < root.dialogStack.length; ++index) {
            if (root.dialogStack[index].id !== dialogId)
                nextStack.push(root.dialogStack[index])
        }
        const entry = { id: dialogId, data: data === undefined ? null : data }
        nextStack.push(entry)
        root.dialogStack = nextStack
        root.openedDialogs = nextStack.map(function(item) { return item.id })
        root.dialogData = entry.data
        root.lastDialogData = entry.data
        root.activeDialog = dialogId
    }

    function closeDialog(id) {
        const requested = id === undefined || id === null ? "" : String(id).trim()
        if (root.dialogStack.length === 0)
            return
        let closedId = ""
        let nextStack = root.dialogStack.slice()
        if (requested.length === 0) {
            closedId = nextStack[nextStack.length - 1].id
            nextStack = nextStack.slice(0, nextStack.length - 1)
        } else {
            const kept = []
            for (let index = 0; index < nextStack.length; ++index) {
                if (closedId.length === 0 && nextStack[index].id === requested) {
                    closedId = requested
                    continue
                }
                kept.push(nextStack[index])
            }
            nextStack = kept
        }
        if (closedId.length === 0)
            return
        root.dialogStack = nextStack
        root.openedDialogs = nextStack.map(function(item) { return item.id })
        root.activeDialog = nextStack.length > 0 ? nextStack[nextStack.length - 1].id : ""
        root.dialogData = nextStack.length > 0 ? nextStack[nextStack.length - 1].data : null
        dialogClosed(closedId)
    }

    function closeAllDialogs() {
        const stacked = root.dialogStack.slice()
        root.dialogStack = []
        root.openedDialogs = []
        root.activeDialog = ""
        root.dialogData = null
        for (let index = 0; index < stacked.length; ++index)
            dialogClosed(stacked[index].id)
    }

    function toggleSidebar() {
        sidebarCollapsed = !sidebarCollapsed
    }

    function toggleMobileSidebar() {
        mobileSidebarOpen = !mobileSidebarOpen
    }

    function openMobileSidebar() {
        mobileSidebarOpen = true
    }

    function closeMobileSidebar() {
        mobileSidebarOpen = false
    }

    function notify(message, type) {
        const text = String(message).trim()
        if (text.length === 0)
            return
        const kind = String(type || "info")
        notifications.push({ message: text, type: kind })
        notification(text, kind)
    }

    function requestEscape() {
        if (activeDialog.length > 0) {
            ++escapeRequests
            const mandatory = activeDialog === "deepfake-disclosure"
                    || activeDialog === "watermark-disclosure"
                    || activeDialog === "idle-disconnect"
                    || activeDialog === "contact" || activeDialog === "enterprise"
            if (!mandatory)
                closeDialog(activeDialog)
            else
                escapeRequested()
            return
        }
        if (mobileSidebarOpen) {
            ++escapeRequests
            closeMobileSidebar()
            return
        }
        ++escapeRequests
        escapeRequested()
    }

    function normalizeSurface(surface) {
        const value = String(surface).trim().toLowerCase()
        return value === "batch" || value === "api" || value === "about" || value === "realtime" ? value : ""
    }

    function setCurrentSurface(surface) {
        ++setCurrentSurfaceCalls
        const normalized = normalizeSurface(surface)
        if (normalized.length === 0) {
            notify("The requested model surface is not available", "warning")
            return
        }
        currentSurface = normalized
        if (normalized === "realtime" || normalized === "batch")
            generationSurface = normalized
    }

    function normalizeModelId(modelId) {
        const id = String(modelId).trim()
        return id === "lucy-latest" ? "lucy-2.6" : id
    }

    function familyForVersion(modelId) {
        const id = normalizeModelId(modelId)
        if (["lucy-2.1", "lucy-2.5", "lucy-2.6"].indexOf(id) >= 0)
            return "lucy"
        if (id === "lucy-restyle-2")
            return "lucy-restyle"
        if (["lucy-vton-3.5", "lucy-vton-3.6"].indexOf(id) >= 0)
            return "lucy-vton"
        return ""
    }

    function canonicalFamily(modelId) {
        let value = String(modelId).trim().toLowerCase()
        if (value.indexOf("/models/") === 0)
            value = value.substring("/models/".length)
        else if (value.startsWith("/"))
            value = value.substring(1)
        if (value === "model")
            return "lucy"
        if (value === "restyle")
            return "lucy-restyle"
        if (["vton", "tryon", "try-on"].indexOf(value) >= 0)
            return "lucy-vton"
        return ["lucy", "lucy-restyle", "lucy-vton"].indexOf(value) >= 0 ? value : ""
    }

    function defaultVersionForFamily(family) {
        if (family === "lucy-restyle")
            return "lucy-restyle-2"
        if (family === "lucy-vton")
            return "lucy-vton-3.6"
        return family === "lucy" ? "lucy-2.6" : ""
    }

    function resolveModelSelection(modelId) {
        let value = String(modelId).trim().toLowerCase()
        let requestedSurface = ""
        const separator = value.lastIndexOf("|")
        if (separator > 0 && separator + 1 < value.length) {
            requestedSurface = value.substring(separator + 1)
            if (requestedSurface !== "realtime" && requestedSurface !== "batch")
                return { family: "", version: "", surface: "" }
            value = value.substring(0, separator)
        }
        const versionFamily = familyForVersion(value)
        if (versionFamily.length > 0)
            return { family: versionFamily, version: normalizeModelId(value), surface: requestedSurface }
        const family = canonicalFamily(value)
        return { family: family, version: defaultVersionForFamily(family), surface: requestedSurface }
    }

    function setCurrentVersion(version) {
        ++setCurrentVersionCalls
        const selection = resolveModelSelection(version)
        if (selection.family.length === 0 || (currentModel.length > 0 && selection.family !== currentModel)) {
            notify("The requested model version is not available", "warning")
            return
        }
        currentVersion = selection.version
        if (selection.surface.length > 0) {
            currentSurface = selection.surface
            generationSurface = selection.surface
        }
    }

    function setSelectedModelKey(key) {
        const value = String(key)
        if (value.indexOf("|") < 0) {
            notify("The requested model version is not available", "warning")
            return
        }
        openModel(value)
    }

    function setAllowedModelIds(modelIds) {
        const normalized = []
        const entries = modelIds === undefined || modelIds === null ? [] : modelIds
        for (const modelId of entries) {
            const id = normalizeModelId(String(modelId).trim())
            if (id.length > 0 && normalized.indexOf(id) < 0)
                normalized.push(id)
        }
        allowedModelIds = normalized
    }

    function applyAllowedModels(bootstrap) {
        const hasEngine = bootstrap && bootstrap.decart !== undefined && bootstrap.decart !== null
        const engine = hasEngine ? bootstrap.decart : null
        const fallback = ["lucy-2.1", "lucy-2.5", "lucy-2.6", "lucy-restyle-2"]
        if (hasEngine && typeof engine !== "object") {
            setAllowedModelIds([])
            return
        }
        if (engine === null || engine.allowed_models === undefined || engine.allowed_models === null) {
            setAllowedModelIds(fallback)
            return
        }
        const configured = engine.allowed_models
        if (typeof configured !== "string" && !Array.isArray(configured)) {
            setAllowedModelIds([])
            return
        }
        const entries = typeof configured === "string" ? configured.split(",") : configured
        if (entries.length === 0 || (typeof configured === "string" && configured.trim().length === 0)) {
            setAllowedModelIds(fallback)
            return
        }
        const known = []
        for (const entry of entries) {
            const id = normalizeModelId(String(entry).trim())
            if (familyForVersion(id).length > 0)
                known.push(id)
        }
        setAllowedModelIds(known)
    }

    function setTenantValidated(validated) {
        tenantValidated = validated === true
    }

    function exactVersionAllowed(modelId) {
        if (allowedModelIds.length === 0)
            return true
        const id = normalizeModelId(modelId)
        return id.length > 0 && allowedModelIds.indexOf(id) >= 0
    }

    function familyRouteAllowed(modelId) {
        const family = canonicalFamily(modelId)
        if (family.length === 0)
            return false
        for (const allowed of allowedModelIds) {
            if (familyForVersion(allowed) === family)
                return true
        }
        return false
    }

    function isModelAllowed(modelId) {
        if (allowedModelIds.length === 0)
            return true
        const value = String(modelId).trim()
        if (value.length === 0)
            return false
        return exactVersionAllowed(value) || familyRouteAllowed(value)
    }

    function validDeepLinkScheme(scheme) {
        return /^[a-z][a-z0-9+.-]{0,62}$/.test(String(scheme).trim().toLowerCase())
    }

    function normalizedDeepLinkSchemes(schemes) {
        const normalized = []
        for (const candidate of schemes) {
            const scheme = String(candidate).trim().toLowerCase()
            if (validDeepLinkScheme(scheme) && normalized.indexOf(scheme) < 0)
                normalized.push(scheme)
        }
        if (normalized.indexOf("omegamorph") < 0)
            normalized.unshift("omegamorph")
        return normalized
    }

    function setDeepLinkSchemes(schemes) {
        deepLinkSchemes = normalizedDeepLinkSchemes(schemes)
    }

    function canonicalProductId(bootstrap) {
        return bootstrap && typeof bootstrap.product === "string" ? bootstrap.product.trim().toLowerCase() : ""
    }

    function deepLinkSchemesForBootstrap(configuredProductId, bootstrap) {
        return normalizedDeepLinkSchemes(["omegamorph", String(configuredProductId), canonicalProductId(bootstrap)])
    }

    function decodeQueryValue(value) {
        if (!/^(?:[A-Za-z0-9_~.%+-]*)$/.test(value))
            return null
        try {
            const decoded = decodeURIComponent(value)
            return decoded.length <= 256 ? decoded : null
        } catch (error) {
            return null
        }
    }

    function parsePaymentDeepLink(raw) {
        const value = String(raw).trim()
        if (value.length === 0 || value.length > 4096 || /[ -#]/.test(value))
            return ({ valid: false })
        let match = /^([A-Za-z][A-Za-z0-9+.-]*):\/\/payment\/([A-Za-z0-9][A-Za-z0-9._:-]{0,159})$/.exec(value)
        if (match && match[1].toLowerCase() === "omegamorph")
            return { valid: true, orderId: match[2], reference: "" }
        match = /^([A-Za-z][A-Za-z0-9+.-]*):\/\/payments\/return\?([^#]+)$/.exec(value)
        if (!match || deepLinkSchemes.indexOf(match[1].toLowerCase()) < 0)
            return ({ valid: false })
        const parts = match[2].split("&")
        if (parts.length < 1 || parts.length > 2)
            return ({ valid: false })
        let orderId = ""
        let reference = ""
        let sawOrder = false
        let sawReference = false
        for (const part of parts) {
            const separator = part.indexOf("=")
            if (separator <= 0)
                return ({ valid: false })
            const key = part.substring(0, separator)
            const decoded = decodeQueryValue(part.substring(separator + 1))
            if (decoded === null)
                return ({ valid: false })
            if (key === "order_id" && !sawOrder) {
                sawOrder = true
                orderId = decoded
            } else if (key === "reference" && !sawReference) {
                sawReference = true
                reference = decoded
            } else {
                return ({ valid: false })
            }
        }
        if (!/^[A-Za-z0-9_-]{1,128}$/.test(orderId))
            return ({ valid: false })
        if (sawReference && !/^[A-Za-z0-9_.~-]{1,256}$/.test(reference))
            return ({ valid: false })
        return { valid: true, orderId: orderId, reference: reference }
    }

    function handleDeepLink(url) {
        const raw = String(url).trim()
        const payment = parsePaymentDeepLink(raw)
        if (payment.valid) {
            openBilling()
            paymentReturnRequested(payment.orderId, payment.reference)
            return true
        }
        let match = /^omegamorph:\/\/([^\/?#@]+)(\/[^?#]*)?(?:\?.*)?$/i.exec(raw)
        if (match && match[1].indexOf(":") < 0) {
            const host = match[1].toLowerCase()
            const path = match[2] || ""
            if (host === "payments" || host === "payment") {
                notify("The payment return link is incomplete", "warning")
                return false
            }
            if (host === "model") {
                const modelMatch = /^\/([^\/]+)\/?$/.exec(path)
                if (!modelMatch) {
                    notify("The link does not identify a supported page", "warning")
                    return false
                }
                openModel(modelMatch[1])
                return true
            }
            if (host === "home") {
                goHome()
                return true
            }
            const destinations = ["studio", "usage", "billing", "auth", "api-keys"]
            if (destinations.indexOf(host) >= 0 && (path.length === 0 || path === "/")) {
                navigateTo("/" + host)
                return true
            }
        }
        match = /^omegamorph:(\/(?:studio|usage|billing|auth|api-keys)\/?)(?:\?.*)?$/i.exec(raw)
        if (match) {
            navigateTo(match[1].replace(/\/$/, ""))
            return true
        }
        notify("Ignored a link from an unrecognized origin", "warning")
        return false
    }

    function quitApp() {
        ++quitCalls
        quitRequested()
    }
}
