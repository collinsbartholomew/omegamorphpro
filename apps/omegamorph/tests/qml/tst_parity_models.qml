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

    Component { id: batchEditor; BatchEditor {} }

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
        compare(reg.title, qsTr("LUCY"))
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

    // Batch editor CONTRACT state -----------------------------------------

    function test_batch_editor_contract_disabled() {
        const { wrapper: wrapper, registry: reg } = registryFor("lucy")
        const editor = createTemporaryObject(batchEditor, root)
        editor.registry = reg

        verify(editor.disabledReason.length > 0, "disabled reason is populated")
        compare(editor.generationState, "unavailable")
        verify(editor.disabledReason.indexOf(qsTr("BATCH GENERATION IS UNAVAILABLE")) >= 0,
               "disabled reason names the backend contract limitation")

        const generate = findByText(editor, qsTr("GENERATE BATCH VIDEO"))
        verify(generate !== null, "generate button present")
        compare(generate.enabled, false, "generate button is disabled, never fakes a submission")
        verify(generate.accessibleDescription.length > 0,
               "generate button describes the limitation")

        wrapper.destroy()
        editor.destroy()
    }
}
