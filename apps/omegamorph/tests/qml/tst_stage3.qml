import QtQuick
import QtTest
import OmegaMorph

TestCase {
    id: root
    name: "Stage3Parity"
    visible: true

    readonly property var routePages: [
        { route: "/", source: "HomePage.qml", objectName: "homePage", accessibleName: "Home" },
        { route: "/models/lucy", source: "LucyModelPage.qml", objectName: "lucyModelPage", accessibleName: "Lucy" },
        { route: "/models/lucy-restyle", source: "RestyleModelPage.qml", objectName: "restyleModelPage", accessibleName: "Lucy Restyle" },
        { route: "/models/lucy-vton", source: "TryOnModelPage.qml", objectName: "tryOnModelPage", accessibleName: "Lucy Virtual Try-On" },
        { route: "/studio", source: "PresetLibraryPage.qml", objectName: "", accessibleName: "Preset Studio library" },
        { route: "/api-keys", source: "AccessKeysPage.qml", objectName: "accessKeysPage", accessibleName: "Access keys" },
        { route: "/usage", source: "UsagePage.qml", objectName: "usagePage", accessibleName: "Usage" },
        { route: "/billing", source: "BillingPage.qml", objectName: "billingPage", accessibleName: "Billing" },
        { route: "/auth", source: "AuthPage.qml", objectName: "authPage", accessibleName: "Welcome back" }
    ]

    readonly property var modelFamilies: [
        {
            route: "/models/lucy",
            title: "Lucy",
            version: "lucy-2.6",
            panel: "lucyDocumentationPanel",
            supportsReference: true
        },
        {
            route: "/models/lucy-restyle",
            title: "Lucy Restyle",
            version: "lucy-restyle-2",
            panel: "restyleDocumentationPanel",
            supportsReference: false
        },
        {
            route: "/models/lucy-vton",
            title: "Lucy Virtual Try-On",
            version: "lucy-vton-3.6",
            panel: "tryOnDocumentationPanel",
            supportsReference: true
        }
    ]

    function init() {
        App.currentRoute = "/"
        App.currentSurface = "realtime"
        App.currentVersion = "lucy-2.6"
        App.tenantValidated = false
        App.allowedModelIds = []
        App.billingCreditsPerSecond = 0.0
        App.billingHdMultiplier = 0.0
        App.activeDialog = ""
        App.mobileSidebarOpen = false
        App.maintenanceMode = false
        Auth.reset()
        Auth.authenticated = false
        Auth.profile = null
        Platform.mobile = false
        Platform.safeAreaInsets = ({ top: 0, right: 0, bottom: 0, left: 0 })
    }

    function cleanup() {
        App.currentRoute = "/"
        App.currentSurface = "realtime"
        App.currentVersion = "lucy-2.6"
        App.tenantValidated = false
        App.allowedModelIds = []
        App.activeDialog = ""
        Platform.mobile = false
        Platform.safeAreaInsets = ({ top: 0, right: 0, bottom: 0, left: 0 })
        Auth.reset()
        Presets.searchText = ""
        Presets.modelFilter = "all"
        Presets.folderFilter = "all"
        Usage.clear()
        Usage.setModelFilter("all")
        Usage.setApiKeyFilter("all")
        Usage.setGroupBy("day")
    }

    function createRouteWindow(width, height) {
        const comp = Qt.createComponent("../../qml/main.qml")
        compare(comp.status, Component.Ready, String(comp.errorString()))
        // The shell synchronizes App.windowWidth/Height on every resize; the
        // form-factor windows must do the same or pages render the wrong layout.
        App.windowWidth = width
        App.windowHeight = height
        const win = createTemporaryObject(comp, null, {
            minimumWidth: 0,
            minimumHeight: 0,
            width: width,
            height: height
        })
        verify(win !== null)
        if (win !== null) {
            waitForRendering(win.contentItem)
            wait(10)
        }
        return win
    }

    function navigateWindow(win, route) {
        App.currentRoute = route
        waitForRendering(win.contentItem)
        wait(10)
    }

    function contentSurface(win) {
        return win.routerItem !== null && win.routerItem.parent !== null ? win.routerItem.parent : null
    }

    function visitItems(item, callback, seen) {
        if (item === null || item === undefined || seen.indexOf(item) >= 0)
            return
        seen.push(item)
        callback(item)
        const entries = item.children !== undefined ? item.children : []
        for (let index = 0; index < entries.length; ++index)
            visitItems(entries[index], callback, seen)
        if (item.item !== undefined && item.item !== null)
            visitItems(item.item, callback, seen)
    }

    function isInteractiveControl(item) {
        if (item.Accessible === undefined || item.Accessible === null)
            return false
        const role = item.Accessible.role
        return role === Accessible.Button || role === Accessible.RadioButton
                || role === Accessible.CheckBox || role === Accessible.Switch
                || role === Accessible.PageTab
    }

    function controlTargetSize(item, dimension) {
        let result = item[dimension]
        const entries = item.children !== undefined ? item.children : []
        for (let index = 0; index < entries.length; ++index) {
            const child = entries[index]
            if (child instanceof MouseArea)
                result = Math.max(result, child[dimension])
        }
        return result
    }

    function insideClippedScroller(item, bounds) {
        let ancestor = item.parent
        while (ancestor !== null && ancestor !== undefined && ancestor !== bounds) {
            if (ancestor.contentWidth !== undefined && ancestor.flickableDirection !== undefined
                    && ancestor.clip === true)
                return true
            ancestor = ancestor.parent
        }
        return false
    }

    function assertPageTouchTargetsAndContainment(page, surface, minimum, context) {
        visitItems(page, function(item) {
            if (!item.visible)
                return
            if (!isInteractiveControl(item) || item.enabled === false)
                return
            const label = context + "/" + (item.Accessible.name.length > 0
                                           ? item.Accessible.name : item.objectName)
            const width = controlTargetSize(item, "width")
            const height = controlTargetSize(item, "height")
            verify(width >= minimum && height >= minimum,
                   label + ": target below " + minimum + " px: " + width + "x" + height)
            const topLeft = item.mapToItem(surface, 0, 0)
            verify(isFinite(topLeft.x) && isFinite(topLeft.y), label + ": non-finite geometry")
            if (insideClippedScroller(item, surface))
                return
            verify(topLeft.x >= -1, label + ": escapes the clipped content surface left: " + topLeft.x)
            verify(topLeft.y >= -1, label + ": escapes the clipped content surface top: " + topLeft.y)
            verify(topLeft.x + item.width <= surface.width + 1,
                   label + ": escapes the clipped content surface right: " + (topLeft.x + item.width))
            verify(topLeft.y + item.height <= surface.height + 1,
                   label + ": escapes the clipped content surface bottom: " + (topLeft.y + item.height))
        }, [])
    }

    Component { id: lucyComp; LucyRegistry {} }
    Component { id: pricingComp; ModelPricingTable {} }
    Component { id: restyleComp; RestyleRegistry {} }
    Component { id: tryonComp; TryOnRegistry {} }
    Component { id: batchComp; BatchEditor {} }
    Component { id: updateComp; UpdateDialog {} }
    Component { id: insufficientComp; InsufficientCreditsDialog {} }
    Component { id: maintenanceComp; MaintenanceView {} }

    function registryEndpoint(version, name) {
        for (const endpoint of version.api.endpoints) {
            if (endpoint.name === name)
                return endpoint
        }
        return null
    }

    function registryParameter(endpoint, name) {
        for (const parameter of endpoint.parameters) {
            if (parameter.name === name)
                return parameter
        }
        return null
    }

    function createRegistryWorkspace(registry, family) {
        const component = Qt.createComponent("../../qml/workspace/ModelWorkspace.qml")
        compare(component.status, Component.Ready, String(component.errorString()))
        const workspace = createTemporaryObject(component, root, {
            modelFamily: family,
            registry: registry.registry
        })
        verify(workspace !== null)
        return workspace
    }

    function test_realtime_offer_allowlist_exclusion_and_inclusion() {
        App.currentSurface = "realtime"
        App.currentVersion = "lucy-vton-3.6"
        App.tenantValidated = false
        App.allowedModelIds = []
        const registry = createTemporaryObject(tryonComp, root)
        const workspace = createRegistryWorkspace(registry, "lucy-vton")
        verify(workspace !== null)
        if (workspace === null)
            return

        compare(workspace.versionOptions.length, 2)
        compare(workspace.selectedVersionId, "lucy-vton-3.6")
        compare(workspace.versionLabel(workspace.selectedVersion), "Lucy Virtual Try-On 3.6")

        App.tenantValidated = true
        App.setAllowedModelIds(["lucy-2.6", "lucy-restyle-2"])
        compare(workspace.versionOptions.length, 0)
        compare(workspace.selectedVersion, null)
        compare(workspace.selectedVersionId, "")
        verify(!workspace.selectVersion("lucy-vton-3.6"))
        compare(App.currentVersion, "lucy-vton-3.6")

        App.currentSurface = "batch"
        compare(workspace.versionOptions.length, 2)
        compare(workspace.selectedVersionId, "lucy-vton-3.6")
        verify(workspace.selectVersion("lucy-vton-3.5"))
        compare(App.currentVersion, "lucy-vton-3.5")
        App.currentSurface = "api"
        compare(workspace.versionOptions.length, 2)
        compare(workspace.selectedVersionId, "lucy-vton-3.5")
        verify(workspace.selectVersion("lucy-vton-3.6"))
        App.currentSurface = "about"
        compare(workspace.versionOptions.length, 2)
        compare(workspace.selectedVersionId, "lucy-vton-3.6")

        App.currentSurface = "realtime"
        compare(workspace.versionOptions.length, 0)
        verify(!workspace.selectVersion("lucy-vton-3.6"))
        App.setAllowedModelIds(["lucy-vton-3.5"])
        compare(workspace.versionOptions.length, 1)
        compare(workspace.versionId(workspace.versionOptions[0]), "lucy-vton-3.5")
        compare(workspace.selectedVersionId, "lucy-vton-3.5")
        compare(workspace.versionLabel(workspace.selectedVersion), "Lucy Virtual Try-On 3.5")
        verify(workspace.selectVersion("lucy-vton-3.5"))
        compare(App.currentVersion, "lucy-vton-3.5")
        verify(!workspace.selectVersion("lucy-vton-3.6"))
        compare(App.currentVersion, "lucy-vton-3.5")
    }

    function test_realtime_offer_uses_exact_membership_not_family_route() {
        App.currentSurface = "realtime"
        App.currentVersion = "lucy-vton-3.6"
        App.tenantValidated = true
        App.setAllowedModelIds(["lucy-vton-3.5"])
        const registry = createTemporaryObject(tryonComp, root)
        const workspace = createRegistryWorkspace(registry, "lucy-vton")
        verify(workspace !== null)
        if (workspace === null)
            return

        verify(App.isModelAllowed("lucy-vton"))
        verify(!App.isModelAllowed("lucy-vton-3.6"))
        verify(!workspace.realtimeVersionAllowed("lucy-vton"))
        verify(!workspace.realtimeVersionAllowed("lucy-vton-3.6"))
        verify(workspace.realtimeVersionAllowed("lucy-vton-3.5"))
        compare(workspace.versionOptions.length, 1)
        compare(workspace.versionId(workspace.versionOptions[0]), "lucy-vton-3.5")
        compare(workspace.selectedVersionId, "lucy-vton-3.5")
        verify(!workspace.selectVersion("lucy-vton-3.6"))
        verify(workspace.selectVersion("lucy-vton-3.5"))
        compare(App.currentVersion, "lucy-vton-3.5")
    }

    function test_realtime_offer_alias_empty_and_offline_defaults() {
        App.currentSurface = "realtime"
        App.currentVersion = "lucy-latest"
        App.tenantValidated = true
        App.setAllowedModelIds(["lucy-latest"])
        const registry = createTemporaryObject(lucyComp, root)
        const workspace = createRegistryWorkspace(registry, "lucy")
        verify(workspace !== null)
        if (workspace === null)
            return

        compare(App.allowedModelIds.join(","), "lucy-2.6")
        compare(workspace.versionOptions.length, 1)
        compare(workspace.selectedVersionId, "lucy-2.6")
        compare(workspace.versionLabel(workspace.selectedVersion), "Lucy 2.6")
        verify(workspace.selectVersion("lucy-latest"))
        compare(App.currentVersion, "lucy-2.6")

        App.setAllowedModelIds(["lucy-latest|realtime"])
        App.currentVersion = "lucy-latest|realtime"
        compare(workspace.versionOptions.length, 1)
        compare(workspace.selectedVersionId, "lucy-2.6")
        verify(workspace.realtimeVersionAllowed("lucy-latest|realtime"))
        verify(!workspace.realtimeVersionAllowed("lucy-latest|batch"))
        verify(!workspace.selectVersion("lucy-latest|batch"))
        verify(workspace.selectVersion("lucy-latest|realtime"))
        compare(App.currentVersion, "lucy-2.6")

        App.setAllowedModelIds([])
        compare(workspace.versionOptions.length, 0)
        compare(workspace.selectedVersion, null)
        compare(workspace.selectedVersionId, "")
        verify(!workspace.selectVersion("lucy-2.6"))
        compare(App.currentVersion, "lucy-2.6")

        App.currentSurface = "batch"
        compare(workspace.versionOptions.length, 3)
        compare(workspace.selectedVersionId, "lucy-2.6")
        App.currentSurface = "api"
        compare(workspace.versionOptions.length, 3)
        compare(workspace.selectedVersionId, "lucy-2.6")
        App.currentSurface = "about"
        compare(workspace.versionOptions.length, 3)
        compare(workspace.selectedVersionId, "lucy-2.6")

        App.currentSurface = "realtime"
        compare(workspace.versionOptions.length, 0)
        App.tenantValidated = false
        compare(workspace.versionOptions.length, 3)
        compare(workspace.selectedVersionId, "lucy-2.6")
        compare(workspace.versionLabel(workspace.selectedVersion), "Lucy 2.6")
        verify(workspace.selectVersion("lucy-2.5"))
        compare(App.currentVersion, "lucy-2.5")
    }

    function test_realtime_api_contract_matches_native_sdk() {
        const streamPath = "/api/v1/realtime/v1/stream"
        const suites = [
            {
                registry: createTemporaryObject(lucyComp, root),
                dimensions: ({ "lucy-2.6": "1280x720", "lucy-2.5": "1280x720", "lucy-2.1": "1088x624" })
            },
            {
                registry: createTemporaryObject(restyleComp, root),
                dimensions: ({ "lucy-restyle-2": "1280x704" })
            },
            {
                registry: createTemporaryObject(tryonComp, root),
                dimensions: ({ "lucy-vton-3.6": "1280x720", "lucy-vton-3.5": "1280x720" })
            }
        ]
        for (const suite of suites) {
            verify(suite.registry !== null)
            compare(suite.registry.realtimeStreamPath, streamPath)
            for (const version of suite.registry.registry.realtimeVersions) {
                compare(version.surface, "realtime", version.key)
                compare(version.generationSupported, true, version.key)
                compare(version.generationKind, "stream", version.key)
                compare(version.api.documentationKey, version.key)
                compare(version.api.endpoints.length, version.supportsReferenceImages ? 5 : 4, version.key)

                const start = registryEndpoint(version, "Declare realtime session")
                const signaling = registryEndpoint(version, "Open realtime signaling")
                const prompt = registryEndpoint(version, "Submit prompt")
                const reference = registryEndpoint(version, "Set reference image")
                const end = registryEndpoint(version, "End realtime session")
                verify(start !== null && signaling !== null && prompt !== null && end !== null, version.key)
                if (start === null || signaling === null || prompt === null || end === null)
                    continue

                compare(start.pathTemplate, "/api/v1/streaming/session-start", version.key)
                compare(start.transport, "http", version.key)
                compare(start.method, "post", version.key)
                const tier = registryParameter(start, "tier")
                verify(tier !== null, version.key)
                if (tier !== null) {
                    const expectedOptions = version.supportsFastMode ? "standard,hd" : "standard"
                    compare(tier.options.join(","), expectedOptions, version.key)
                    compare(tier.defaultValue, "standard", version.key)
                    compare(tier.description,
                            version.supportsFastMode
                            ? "Speed selection: standard or HD; HD represents fast mode."
                            : "Speed selection: standard; fast/HD is unavailable for this model.",
                            version.key)
                }

                compare(signaling.pathTemplate, streamPath, version.key)
                compare(signaling.transport, "websocket", version.key)
                compare(signaling.method, "connect", version.key)
                compare(signaling.summary,
                        "Opens Decart SDK signaling by appending /v1/stream to the session-start realtime_base_url; LiveKit carries media.",
                        version.key)
                compare(signaling.parameters.map(function(parameter) { return parameter.name }).join(","),
                        "api_key,model,user_agent,stream", version.key)
                verify(registryParameter(signaling, "tier") === null, version.key)
                verify(registryParameter(signaling, "session_id") === null, version.key)
                verify(registryParameter(signaling, "product") === null, version.key)
                verify(registryParameter(signaling, "frontend_id") === null, version.key)
                verify(registryParameter(signaling, "device_id") === null, version.key)
                const stream = registryParameter(signaling, "stream")
                verify(stream !== null, version.key)
                if (stream !== null) {
                    verify(stream.description.indexOf(suite.dimensions[version.id]) >= 0,
                           version.key + ": " + stream.description)
                    verify(stream.description.indexOf("30 frames per second") >= 0, version.key)
                }

                compare(prompt.pathTemplate, streamPath, version.key)
                compare(prompt.messageType, "prompt", version.key)
                const promptParameter = registryParameter(prompt, "prompt")
                verify(promptParameter !== null, version.key)
                if (promptParameter !== null) {
                    compare(promptParameter.required, suite.registry.registry.family !== "lucy-vton", version.key)
                    compare(promptParameter.maximumLength, 3500, version.key)
                }
                compare(reference !== null, version.supportsReferenceImages, version.key)
                if (reference !== null) {
                    compare(reference.pathTemplate, streamPath, version.key)
                    compare(reference.messageType, "set_image", version.key)
                    const image = registryParameter(reference, "image_data")
                    verify(image !== null, version.key)
                    if (image !== null) {
                        compare(image.maximumBytes, 6 * 1024 * 1024, version.key)
                        compare(image.nullable, true, version.key)
                    }
                }
                compare(end.pathTemplate, "/api/v1/streaming/end", version.key)
            }
        }
    }

    function test_batch_api_and_capability_contracts() {
        const suites = [
            {
                registry: createTemporaryObject(lucyComp, root),
                standardCredits: 4,
                reference: true,
                promptRequired: false,
                promptOrReference: true,
                about: "Edit entire videos with text prompts and optional reference images. Lucy supports videos up to 30 minutes, making it easy to edit full videos from start to finish in a single workflow."
            },
            {
                registry: createTemporaryObject(restyleComp, root),
                standardCredits: 1,
                reference: false,
                promptRequired: true,
                promptOrReference: false,
                about: "Apply a new visual style to entire videos - not just short scenes. LSD Long-Form supports videos of any length up to 30 minutes, making it easy to restyle full videos from start to finish in a single workflow."
            },
            {
                registry: createTemporaryObject(tryonComp, root),
                standardCredits: 4,
                reference: true,
                promptRequired: false,
                promptOrReference: true,
                about: "Apply garments to a full-length video in one shot. Upload a video of a person along with a reference image of the outfit — or describe it with a prompt — and Lucy Virtual Try-On dresses the subject realistically, preserving motion, body shape, and the surrounding scene from the original clip."
            }
        ]
        for (const suite of suites) {
            verify(suite.registry !== null)
            compare(suite.registry.registry.batchAboutDescription, suite.about)
            for (const version of suite.registry.registry.batchVersions) {
                compare(version.surface, "batch", version.key)
                compare(version.generationSupported, false, version.key)
                compare(version.generationKind, "queue", version.key)
                compare(version.output, "video", version.key)
                compare(version.generationDisabledReason, suite.registry.batchUnavailableReason, version.key)
                compare(version.supportsFastMode, false, version.key)
                compare(version.supportsReferenceImages, suite.reference, version.key)
                compare(version.promptRequired, suite.promptRequired, version.key)
                compare(version.promptOrReferenceRequired, suite.promptOrReference, version.key)
                compare(version.creditRates.length, 1, version.key)
                compare(version.creditRates[0].resolution, "720p", version.key)
                compare(version.creditRates[0].standardCreditsPerSecond, suite.standardCredits, version.key)
                compare(version.creditRates[0].fastCreditsPerSecond, null, version.key)
                compare(version.api.documentationKey, version.key)
                compare(version.api.summary, suite.registry.batchUnavailableReason, version.key)
                compare(version.api.endpoints.length, 1, version.key)
                const endpoint = version.api.endpoints[0]
                compare(endpoint.supported, false, version.key)
                compare(endpoint.transport, "unavailable", version.key)
                compare(endpoint.method, "none", version.key)
                compare(endpoint.pathTemplate, "", version.key)
                compare(endpoint.summary, suite.registry.batchUnavailableReason, version.key)
                compare(endpoint.unavailableReason, suite.registry.batchUnavailableReason, version.key)
                compare(endpoint.parameters.length, 0, version.key)
            }
        }
    }

    function test_lucy_registry_variants_and_media() {
        const registry = createTemporaryObject(lucyComp, root)
        compare(registry.registry.versions.length, 6)
        compare(registry.registry.defaultVersion, "lucy-2.6")
        compare(registry.realtime26.supportsReferenceImages, true)
        compare(registry.realtime25.supportsReferenceImages, true)
        compare(registry.realtime21.supportsReferenceImages, false)
        compare(registry.realtime26.creditRates[0].standardCreditsPerSecond, 2)
        compare(registry.realtime26.creditRates[0].fastCreditsPerSecond, 4)
        compare(registry.realtime21.creditRates[0].fastCreditsPerSecond, null)
        compare(registry.batch26.generationSupported, false)
        compare(registry.batch26.generationDisabledReason, registry.batchUnavailableReason)
        compare(registry.registry.realtimeExamples.length, 3)
        compare(registry.registry.aboutClips.length, 3)
        verify(registry.registry.poster.endsWith(".webp"))
    }

    function test_restyle_registry_and_pricing() {
        const registry = createTemporaryObject(restyleComp, root)
        compare(registry.registry.versions.length, 2)
        compare(registry.realtime.id, "lucy-restyle-2")
        compare(registry.batch.id, "lucy-restyle-2")
        compare(registry.realtime.creditRates[0].standardCreditsPerSecond, 1)
        compare(registry.batch.generationSupported, false)
        compare(registry.batch.generationDisabledReason, registry.batchUnavailableReason)
        compare(registry.registry.realtimeExamples.length, 3)
        compare(registry.registry.aboutClips.length, 3)
        compare(registry.pricing[0].credits, 1)
    }

    function test_tryon_registry_and_missing_clip_contract() {
        const registry = createTemporaryObject(tryonComp, root)
        compare(registry.registry.versions.length, 4)
        compare(registry.registry.defaultVersion, "lucy-vton-3.6")
        compare(registry.realtime36.creditRates[0].standardCreditsPerSecond, 2)
        compare(registry.realtime36.creditRates[0].fastCreditsPerSecond, 4)
        compare(registry.batch36.generationSupported, false)
        compare(registry.batch36.supportsReferenceImages, true)
        compare(registry.registry.aboutClips.length, 2)
        verify(registry.registry.aboutClips[0].endsWith("01.mp4"))
        verify(registry.registry.aboutClips[1].endsWith("03.mp4"))
        verify(!registry.registry.aboutClips[0].endsWith("02.mp4") && !registry.registry.aboutClips[1].endsWith("02.mp4"))
    }

    function test_batch_disabled_contract_and_validation() {
        const registry = createTemporaryObject(lucyComp, root)
        const editor = createTemporaryObject(batchComp, root, {
            modelFamily: "lucy",
            registry: registry.registry,
            currentVersion: "lucy-2.6"
        })
        compare(editor.resolvedVersion.surface, "batch")
        compare(editor.generationState, "unavailable")
        compare(editor.disabledReason, registry.batchUnavailableReason)
        editor.confirmUnavailable()
        verify(editor.validationError.length > 0)
        verify(!editor.inputReady)
        verify(!editor.chooseVideo("file:///tmp/input.txt"))
        verify(editor.inputError.length > 0)
        verify(editor.chooseVideo("file:///tmp/input.mp4"))
        editor.prompt = "Replace the background with a studio"
        editor.confirmUnavailable()
        compare(editor.validationError, "")
        compare(editor.statusMessage, editor.disabledReason)
        compare(editor.outputUrl.toString(), "")
        compare(editor.generationProgress, 0)
    }

    function test_tryon_batch_reference_contract() {
        const registry = createTemporaryObject(tryonComp, root)
        const editor = createTemporaryObject(batchComp, root, {
            modelFamily: "lucy-vton",
            registry: registry.registry,
            currentVersion: "lucy-vton-3.6"
        })
        compare(editor.supportsReference, true)
        compare(editor.instructionsRequired, true)
        verify(!editor.chooseReference("file:///tmp/garment.txt"))
        verify(editor.referenceError.length > 0)
        verify(!editor.referenceReady)
        compare(editor.outputUrl.toString(), "")
    }

    function test_update_dialog_native_open() {
        App.activeDialog = ""
        App.updateAvailable = true
        App.updateVersion = "1.0.1"
        App.updateUrl = "qrc:/updates/manifest.json"
        Platform.openedUrls = []
        const dialog = createTemporaryObject(updateComp, root)
        App.activeDialog = "update-available"
        tryVerify(function() { return dialog.opened }, 2000)
        compare(dialog.hasDownloadAddress, true)
        verify(dialog.openUpdate())
        compare(Platform.openedUrls.length, 1)
        compare(Platform.openedUrls[0], App.updateUrl)
        App.activeDialog = ""
        App.updateAvailable = false
        App.updateUrl = ""
    }

    function test_insufficient_credits_destinations() {
        Billing.totalCredits = 1.25
        Auth.authenticated = true
        App.dialogData = { message: "Additional credits are required" }
        const dialog = createTemporaryObject(insufficientComp, root)
        App.activeDialog = "insufficient-credits"
        tryVerify(function() { return dialog.opened }, 2000)
        compare(dialog.reasonMessage, "Additional credits are required")
        compare(dialog.destination, "add-credits")
        dialog.continueAction()
        compare(App.activeDialog, "add-credits")
        Auth.authenticated = false
        compare(dialog.destination, "auth")
        dialog.continueAction()
        compare(App.currentRoute, "/auth")
        App.activeDialog = ""
        Auth.authenticated = false
    }

    function test_maintenance_blocking_state() {
        App.maintenanceMode = true
        App.maintenanceMessage = "Scheduled maintenance"
        App.maintenanceUntil = "2026-12-01T00:00:00Z"
        const view = createTemporaryObject(maintenanceComp, root)
        compare(view.maintenanceActive, true)
        compare(view.visible, true)
        compare(view.messageText, "Scheduled maintenance")
        compare(view.untilText, "2026-12-01T00:00:00Z")
        compare(view.z, Theme.zLock)
        App.maintenanceMode = false
        compare(view.visible, false)
    }

    function test_every_declared_route_loads_its_recovered_page() {
        failOnWarning(/QML Connections: Detected function .* in Connections element/)
        failOnWarning(/Unable to assign \[undefined\] to /)
        const win = createRouteWindow(1280, 800)
        verify(win !== null)
        if (win === null)
            return
        const surface = contentSurface(win)
        verify(surface !== null)
        let previousPage = null
        for (const spec of routePages) {
            navigateWindow(win, spec.route)
            compare(win.routerItem.pageStatus, Component.Ready, spec.route + ": router did not finish loading")
            compare(win.routerItem.pageSource, spec.source, spec.route + ": wrong page source")
            const page = win.pageItem
            verify(page !== null, spec.route + ": recovered page missing")
            if (page === null)
                continue
            compare(page.visible, true, spec.route)
            if (spec.objectName.length > 0)
                compare(page.objectName, spec.objectName, spec.route)
            else
                compare(page.Accessible.name, spec.accessibleName, spec.route)
            if (previousPage !== null)
                verify(page !== previousPage,
                      spec.route + ": router kept the previously recovered page alive")
            previousPage = page
            const topLeft = page.mapToItem(surface, 0, 0)
            verify(topLeft.x >= -1 && topLeft.y >= -1,
                   spec.route + ": page escapes the content surface origin")
            verify(topLeft.x + page.width <= surface.width + 1,
                   spec.route + ": page overflows the content surface width")
            verify(topLeft.y + page.height <= surface.height + 1,
                   spec.route + ": page overflows the content surface height")
            assertPageTouchTargetsAndContainment(page, surface, Metrics.minimumTargetSize, spec.route)
        }
        navigateWindow(win, "/no-such-recovered-route")
        compare(win.routerItem.pageSource, "",
                "unknown routes must not resolve any recovered page")
        compare(win.pageItem, null, "unknown routes must not keep a recovered page alive")
        win.destroy()
        wait(50)
    }

    function test_model_workspaces_cover_all_families_surfaces_and_unique_titles() {
        const win = createRouteWindow(1280, 800)
        verify(win !== null)
        if (win === null)
            return
        const titles = []
        for (const family of modelFamilies) {
            App.currentSurface = "realtime"
            App.currentVersion = family.version
            navigateWindow(win, family.route)
            const page = win.pageItem
            verify(page !== null, family.route + ": recovered page missing")
            const workspace = page.workspaceItem
            verify(workspace !== null, family.route + ": workspace missing")
            compare(workspace.title, family.title, family.route + ": workspace title")
            verify(titles.indexOf(workspace.title) < 0,
                   "duplicate workspace title across model families: " + workspace.title)
            titles.push(workspace.title)
            compare(workspace.Accessible.name, family.title, family.route + ": accessible name")
            compare(workspace.selectedVersionId, family.version, family.route + ": default version")
            let versionControl = null
            visitItems(workspace, function(item) {
                if (versionControl === null && item.Accessible !== undefined
                        && item.Accessible.name === "Model version")
                    versionControl = item
            }, [])
            verify(versionControl !== null, family.route + ": version selector missing")
            verify(versionControl.contentItem.implicitWidth <= versionControl.contentItem.width + 1,
                   family.route + ": version selector elides its current label")
            compare(workspace.batchItem, null, family.route)
            compare(workspace.documentationItem, null, family.route)
            compare(workspace.aboutItem, null, family.route)
            verify(workspace.realtimeItem !== null, family.route + ": realtime surface missing")
            compare(workspace.realtimeItem.splitControls,
                    App.windowWidth >= Metrics.desktopBreakpoint,
                    family.route + ": responsive workspace columns")

            const firstRealtime = workspace.realtimeItem
            verify(workspace.selectSurface("batch"), family.route + ": batch surface switch")
            compare(workspace.realtimeItem, firstRealtime, family.route + ": realtime surface must be retained")
            const batch = workspace.batchItem
            verify(batch !== null, family.route + ": batch editor missing")
            compare(batch.generationState, "unavailable", family.route)
            verify(batch.disabledReason.length > 0, family.route + ": batch contract reason missing")
            compare(batch.supportsReference, family.supportsReference, family.route)
            compare(batch.inputReady, false, family.route)

            verify(workspace.selectSurface("api"), family.route + ": api surface switch")
            compare(workspace.batchItem, batch, family.route + ": batch surface must be retained")
            verify(workspace.documentationItem !== null, family.route + ": documentation surface missing")
            compare(workspace.documentationItem.objectName, family.panel, family.route)
            const firstDocumentation = workspace.documentationItem

            verify(workspace.selectSurface("about"), family.route + ": about surface switch")
            compare(workspace.documentationItem, firstDocumentation, family.route + ": documentation surface must be retained")
            verify(workspace.aboutItem !== null, family.route + ": about surface missing")
            compare(workspace.aboutItem.objectName, family.panel, family.route)
        }
        compare(titles.length, modelFamilies.length)
        App.currentSurface = "realtime"
        win.destroy()
        wait(50)
    }

    function test_mobile_pages_meet_touch_minimum_and_containment() {
        Platform.mobile = true
        const win = createRouteWindow(390, 844)
        verify(win !== null)
        if (win === null)
            return
        const surface = contentSurface(win)
        verify(surface !== null)
        compare(win.mobileLayout, true, "mobile form factor")
        for (const spec of routePages) {
            navigateWindow(win, spec.route)
            const page = win.pageItem
            verify(page !== null, spec.route + ": recovered page missing")
            if (page === null)
                continue
            assertPageTouchTargetsAndContainment(page, surface, Metrics.minimumTouchTarget,
                                                 "mobile " + spec.route)
        }
        Platform.mobile = false
        win.destroy()
        wait(50)
    }

    function test_desktop_pages_meet_target_minimum_and_containment() {
        const win = createRouteWindow(1280, 800)
        verify(win !== null)
        if (win === null)
            return
        const surface = contentSurface(win)
        verify(surface !== null)
        compare(win.mobileLayout, false, "desktop form factor")
        for (const spec of routePages) {
            navigateWindow(win, spec.route)
            const page = win.pageItem
            verify(page !== null, spec.route + ": recovered page missing")
            if (page === null)
                continue
            assertPageTouchTargetsAndContainment(page, surface, Metrics.desktopTargetMin,
                                                 "desktop " + spec.route)
        }
    }

    function collectRateRows(table) {
        let standardRow = null
        let fastRow = null
        for (const row of table.rows) {
            if (row.fast === true)
                fastRow = row
            else
                standardRow = row
        }
        return { standard: standardRow, fast: fastRow }
    }

    function test_pricing_rates_follow_backend_bootstrap() {
        const lucy = createTemporaryObject(lucyComp, root)
        verify(lucy !== null)
        let version = null
        for (const candidate of lucy.registry.versions) {
            if (candidate.key === "lucy-2.6|realtime")
                version = candidate
        }
        verify(version !== null)
        const fallback = createTemporaryObject(pricingComp, root, { modelVersion: version })
        verify(fallback !== null)
        let rows = collectRateRows(fallback)
        verify(rows.standard !== null)
        verify(rows.fast !== null)
        compare(rows.standard.credits, 2, "registry fallback before bootstrap")
        compare(rows.fast.credits, 4, "registry fallback before bootstrap")

        App.billingCreditsPerSecond = 6.0
        App.billingHdMultiplier = 1.5
        rows = collectRateRows(fallback)
        compare(rows.standard.credits, 6, "backend credits per second")
        compare(rows.fast.credits, 9, "backend hd multiplier applied")

        App.billingCreditsPerSecond = 0.0
        App.billingHdMultiplier = 0.0
        rows = collectRateRows(fallback)
        compare(rows.standard.credits, 2, "registry values return without bootstrap")
        compare(rows.fast.credits, 4, "registry values return without bootstrap")
        fallback.destroy()
        lucy.destroy()
    }
}
