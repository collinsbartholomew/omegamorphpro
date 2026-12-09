import QtQuick
import QtTest
import OmegaMorph
import "../../qml/workspace"

TestCase {
    id: root
    name: "ParityModels"

    // Fixtures -------------------------------------------------------------

    Component { id: lucyReg; LucyRegistry {} }
    Component { id: restyleReg; RestyleRegistry {} }
    Component { id: tryOnReg; TryOnRegistry {} }

    Component { id: apiPanel; ModelApiPanel {} }
    Component { id: aboutPanel; ModelAboutPanel {} }
    Component { id: lucyDoc; LucyDocumentationPanel {} }
    Component { id: restyleDoc; RestyleDocumentationPanel {} }
    Component { id: tryOnDoc; TryOnDocumentationPanel {} }
    Component { id: batchEditor; BatchEditor {} }
    Component { id: pricingTable; ModelPricingTable {} }

    // Helpers --------------------------------------------------------------

    // Returns the QtObject wrapper plus the inner registry object it exposes.
    function registryFor(family) {
        let wrapper
        if (family === "lucy")
            wrapper = createTemporaryObject(lucyReg, root)
        else if (family === "lucy-restyle")
            wrapper = createTemporaryObject(restyleReg, root)
        else
            wrapper = createTemporaryObject(tryOnReg, root)
        return { wrapper: wrapper, registry: wrapper.registry }
    }

    function versionByIdAndSurface(registry, id, surface) {
        const versions = registry.versions
        for (let i = 0; i < versions.length; ++i) {
            const candidate = versions[i]
            if (candidate.id === id && candidate.surface === surface)
                return candidate
        }
        return null
    }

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

    function findByText(item, text) {
        if (item.text !== undefined && item.text === text)
            return item
        for (let i = 0; i < item.children.length; ++i) {
            const found = findByText(item.children[i], text)
            if (found !== null)
                return found
        }
        return null
    }

    // Registry / version data contract ------------------------------------

    function test_lucy_registry_matches_contract() {
        const { wrapper: wrapper, registry: reg } = registryFor("lucy")
        compare(reg.id, "lucy")
        compare(reg.family, "lucy")
        compare(reg.title, qsTr("Lucy"))
        compare(reg.defaultVersion, "lucy-2.6")

        const versions = reg.versions
        verify(versions.length === 6, "lucy registry carries 6 versions")

        const v26 = versionByIdAndSurface(reg, "lucy-2.6", "realtime")
        verify(v26 !== null, "lucy-2.6 realtime version present")
        compare(v26.generationSupported, true)
        compare(v26.supportsReferenceImages, true)
        compare(v26.creditRates.length, 1)
        compare(v26.creditRates[0].standardCreditsPerSecond, 2)
        compare(v26.creditRates[0].fastCreditsPerSecond, 4)

        const v21 = versionByIdAndSurface(reg, "lucy-2.1", "realtime")
        verify(v21 !== null, "lucy-2.1 realtime version present")
        verify(v21.creditRates[0].fastCreditsPerSecond === null, "lucy-2.1 has no fast rate")
        compare(v21.supportsReferenceImages, false)

        const b26 = versionByIdAndSurface(reg, "lucy-2.6", "batch")
        verify(b26 !== null, "lucy-2.6 batch version present")
        compare(b26.generationSupported, false)
        verify(b26.generationDisabledReason.length > 0, "batch carries an honest disabled reason")

        wrapper.destroy()
    }

    function test_restyle_registry_matches_contract() {
        const { wrapper: wrapper, registry: reg } = registryFor("lucy-restyle")
        compare(reg.id, "lucy-restyle")
        compare(reg.defaultVersion, "lucy-restyle-2")

        const realtime = versionByIdAndSurface(reg, "lucy-restyle-2", "realtime")
        verify(realtime !== null)
        compare(realtime.generationSupported, true)
        compare(realtime.supportsReferenceImages, false)
        compare(realtime.creditRates[0].standardCreditsPerSecond, 1)
        verify(realtime.creditRates[0].fastCreditsPerSecond === null)

        const batch = versionByIdAndSurface(reg, "lucy-restyle-2", "batch")
        verify(batch !== null)
        compare(batch.generationSupported, false)
        verify(batch.generationDisabledReason.length > 0)

        wrapper.destroy()
    }

    function test_tryon_registry_matches_contract() {
        const { wrapper: wrapper, registry: reg } = registryFor("lucy-vton")
        compare(reg.id, "lucy-vton")
        compare(reg.defaultVersion, "lucy-vton-3.6")

        const v36 = versionByIdAndSurface(reg, "lucy-vton-3.6", "realtime")
        verify(v36 !== null)
        compare(v36.generationSupported, true)
        compare(v36.supportsReferenceImages, true)
        compare(v36.creditRates[0].standardCreditsPerSecond, 2)
        compare(v36.creditRates[0].fastCreditsPerSecond, 4)

        const b36 = versionByIdAndSurface(reg, "lucy-vton-3.6", "batch")
        verify(b36 !== null)
        compare(b36.generationSupported, false)
        verify(b36.generationDisabledReason.length > 0)

        wrapper.destroy()
    }

    // Billing-rate display (server-driven) --------------------------------

    function test_pricing_applies_server_rates() {
        const { wrapper: wrapper, registry: reg } = registryFor("lucy")
        const v26 = versionByIdAndSurface(reg, "lucy-2.6", "realtime")
        verify(v26 !== null)

        const table = createTemporaryObject(pricingTable, root)
        table.modelVersion = v26

        const rowsFor = function() {
            const rows = table.rows
            return {
                standard: rows.find(function(row) { return row.fast !== true }),
                fast: rows.find(function(row) { return row.fast === true })
            }
        }

        let rows = rowsFor()
        verify(rows.standard !== null && rows.fast !== null, "pricing rows include standard and fast")

        // No server rates yet: falls back to the version's own credit rates.
        compare(rows.standard.credits, 2)
        compare(rows.fast.credits, 4)

        // Server rates override: credits per second and HD multiplier.
        App.billingCreditsPerSecond = 5
        App.billingHdMultiplier = 3
        rows = rowsFor()
        compare(rows.standard.credits, 5, "server credits per second override")
        compare(rows.fast.credits, 15, "server HD multiplier applied")

        // Fallback restored when server rates are cleared.
        App.billingCreditsPerSecond = 0
        App.billingHdMultiplier = 1
        rows = rowsFor()
        compare(rows.standard.credits, 2)
        compare(rows.fast.credits, 4)

        table.destroy()
        wrapper.destroy()
    }

    // Batch editor CONTRACT state -----------------------------------------

    function test_batch_editor_contract_disabled() {
        const { wrapper: wrapper, registry: reg } = registryFor("lucy")
        const editor = createTemporaryObject(batchEditor, root)
        editor.registry = reg

        verify(editor.disabledReason.length > 0, "disabled reason is populated")
        compare(editor.generationState, "unavailable")
        verify(editor.disabledReason.indexOf(qsTr("Batch generation is unavailable")) >= 0,
               "disabled reason names the backend contract limitation")

        const generate = findByText(editor, qsTr("Generate batch video"))
        verify(generate !== null, "generate button present")
        compare(generate.enabled, false, "generate button is disabled, never fakes a submission")
        verify(generate.accessibleDescription.length > 0,
               "generate button describes the limitation")

        wrapper.destroy()
        editor.destroy()
    }

    // API panel states -----------------------------------------------------

    function test_api_panel_content_state() {
        const { wrapper: wrapper, registry: reg } = registryFor("lucy")
        const v26 = versionByIdAndSurface(reg, "lucy-2.6", "realtime")
        const panel = createTemporaryObject(apiPanel, root)
        panel.modelFamily = "lucy"
        panel.registry = reg
        panel.modelVersion = v26
        panel.surface = "realtime"
        panel.realtimeExamples = reg.media.realtimeExamples

        verify(panel.contentVisible, "API panel shows content for a resolved version")
        verify(!panel.loadingVisible && !panel.errorVisible && !panel.emptyVisible,
               "no loading/error/empty state in content")
        verify(panel.headerLabel.length > 0, "header label resolved")
        verify(panel.endpointCount > 0, "endpoints listed")
        verify(panel.Accessible.name.length > 0, "accessible name set")

        panel.destroy()
        wrapper.destroy()
    }

    function test_api_panel_batch_surface() {
        const { wrapper: wrapper, registry: reg } = registryFor("lucy")
        const b26 = versionByIdAndSurface(reg, "lucy-2.6", "batch")
        const panel = createTemporaryObject(apiPanel, root)
        panel.modelFamily = "lucy"
        panel.registry = reg
        panel.modelVersion = b26
        panel.surface = "batch"

        verify(panel.contentVisible, "API panel shows content for batch surface")
        verify(panel.batchSurface, "batch surface flag set")
        verify(panel.generationBlocked, "batch generation reported blocked")
        verify(panel.blockedReason.length > 0, "batch blocked reason populated")

        const unavailable = findByAccessibleName(panel, qsTr("Unavailable"))
        verify(unavailable !== null, "batch endpoint marked unavailable")

        panel.destroy()
        wrapper.destroy()
    }

    function test_api_panel_error_and_empty_states() {
        const panel = createTemporaryObject(apiPanel, root)
        panel.modelFamily = "lucy"
        panel.registry = []
        panel.modelVersion = null
        panel.surface = "realtime"

        verify(panel.emptyVisible, "empty state when no version resolves")
        verify(!panel.contentVisible && !panel.loadingVisible && !panel.errorVisible,
               "only empty state active")

        panel.error = qsTr("Upstream catalog is unreachable")
        verify(panel.errorVisible, "error state shown")
        verify(!panel.emptyVisible && !panel.contentVisible && !panel.loadingVisible,
               "only error state active")

        panel.loading = true
        panel.error = ""
        verify(panel.loadingVisible, "loading state shown")
        verify(!panel.contentVisible && !panel.errorVisible && !panel.emptyVisible,
               "only loading state active")

        panel.destroy()
    }

    // About panel states ---------------------------------------------------

    function test_about_panel_states() {
        const { wrapper: wrapper, registry: reg } = registryFor("lucy")
        const panel = createTemporaryObject(aboutPanel, root)
        panel.modelFamily = "lucy"
        panel.family = reg
        panel.generationSurface = "realtime"

        verify(panel.contentVisible, "about panel shows content")
        verify(panel.effectiveHeadline.length > 0, "headline resolved")
        verify(panel.clipCount > 0, "example clips listed")

        panel.loading = true
        verify(panel.loadingVisible, "about loading state")
        verify(!panel.contentVisible && !panel.errorVisible, "only loading active")

        panel.loading = false
        panel.error = qsTr("Catalog snapshot unavailable")
        verify(panel.errorVisible, "about error state")
        verify(!panel.contentVisible && !panel.loadingVisible, "only error active")

        panel.destroy()
        wrapper.destroy()
    }

    // Documentation panel surface switching --------------------------------

    function test_documentation_panel_switches_surface() {
        const doc = createTemporaryObject(lucyDoc, root)
        compare(doc.surface, "api")
        compare(doc.apiSurface, "realtime")

        doc.changeApiSurface("batch")
        compare(doc.apiSurface, "batch")
        compare(doc.generationSurface, "batch", "API surface change propagates to generation surface")
        verify(doc.documentationVersion !== null && doc.documentationVersion.surface === "batch",
               "documentation version follows the batch surface")

        doc.surface = "about"
        verify(doc.panelItem !== null, "about view loads")

        doc.destroy()
    }

    function test_restyle_and_tryon_documentation_surface() {
        for (const [family, comp] of [
            ["lucy-restyle", restyleDoc],
            ["lucy-vton", tryOnDoc]
        ]) {
            const doc = createTemporaryObject(comp, root)
            compare(doc.apiSurface, "realtime")
            doc.changeApiSurface("batch")
            compare(doc.apiSurface, "batch")
            compare(doc.generationSurface, "batch", family + " documentation propagates generation surface")
            verify(doc.documentationVersion !== null && doc.documentationVersion.surface === "batch",
                   family + " documentation version follows the batch surface")
            doc.destroy()
        }
    }
}
