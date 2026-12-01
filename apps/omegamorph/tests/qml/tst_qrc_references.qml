import QtQuick
import QtTest

TestCase {
    id: root
    name: "QrcReferences"

    Component { id: documentComponent; TextEdit { visible: false } }

    // Assets that the recovered source capture never contained.  They must
    // stay declared as absent and must never be referenced or bundled.
    readonly property var knownAbsentPaths: ["models/about/lucy-vton/02.mp4"]

    function readDocument(url) {
        const editor = createTemporaryObject(documentComponent, root)
        editor.textDocument.source = url
        tryVerify(function() { return editor.textDocument.status === 2 || editor.textDocument.status === 5 }, 2000)
        const result = { status: editor.textDocument.status, text: editor.text }
        editor.destroy()
        return result
    }

    function aliasesFromQrc(text) {
        const aliases = []
        const expression = /<file\s+alias="([^"]+)"\s*>/g
        let match = expression.exec(text)
        while (match !== null) {
            aliases.push(match[1])
            match = expression.exec(text)
        }
        return aliases
    }

    // Parses "<file alias="X">Y</file>" pairs so that the alias and the
    // bundled file path can be compared.
    function fileEntriesFromQrc(text) {
        const entries = []
        const expression = /<file\s+alias="([^"]+)"\s*>([^<]*)<\/file>/g
        let match = expression.exec(text)
        while (match !== null) {
            entries.push({ alias: match[1], entry: match[2].trim() })
            match = expression.exec(text)
        }
        return entries
    }

    function referencesFromSource(text) {
        const references = []
        const expression = /qrc:\/[^"'\\\s]+/g
        let match = expression.exec(text)
        while (match !== null) {
            references.push(match[0])
            match = expression.exec(text)
        }
        return references
    }

    function aliasFor(reference) {
        const prefix = "qrc:/"
        return reference.indexOf(prefix) === 0 ? reference.substring(prefix.length) : ""
    }

    function referenceExists(reference, aliases) {
        const alias = aliasFor(reference)
        if (alias.length === 0)
            return false
        if (alias.charAt(alias.length - 1) === "/") {
            for (let index = 0; index < aliases.length; ++index) {
                if (aliases[index].indexOf(alias) === 0)
                    return true
            }
            return false
        }
        return aliases.indexOf(alias) >= 0
    }

    function referenceIsSafe(reference) {
        const alias = aliasFor(reference)
        if (alias.length === 0)
            return false
        if (alias.indexOf("..") >= 0 || alias.indexOf("\\") >= 0)
            return false
        if (alias.indexOf("?") >= 0 || alias.indexOf("#") >= 0)
            return false
        if (alias.indexOf("//") >= 0)
            return false
        return true
    }

    function collectQrcStrings(value, result) {
        if (typeof value === "string") {
            if (value.indexOf("qrc:/") === 0)
                result.push(value)
            return
        }
        if (Array.isArray(value)) {
            for (let index = 0; index < value.length; ++index)
                collectQrcStrings(value[index], result)
            return
        }
        if (value !== null && typeof value === "object") {
            for (const key in value)
                collectQrcStrings(value[key], result)
        }
    }

    // --- manifest classification mirror (tests/check_assets.py rules) ---------

    function familyCategory(prefix, path) {
        const remainder = path.substring(prefix.length)
        const slash = remainder.indexOf("/")
        if (slash > 0)
            return prefix + remainder.substring(0, slash)
        return prefix.replace(/\/$/, "")
    }

    function categoryFor(path) {
        if (path.indexOf("homepage/hero/") === 0)
            return familyCategory("homepage/hero/", path)
        if (path.indexOf("homepage/models") === 0)
            return "homepage/models"
        if (path.indexOf("models/realtime/") === 0)
            return familyCategory("models/realtime/", path)
        if (path.indexOf("models/about/") === 0)
            return familyCategory("models/about/", path)
        if (path.indexOf("presets/garments") === 0)
            return "presets/garments"
        if (path.indexOf("presets") === 0)
            return "presets"
        if (path.indexOf("fonts") === 0)
            return "fonts"
        return "misc"
    }

    function mediaKindFor(path) {
        const dot = path.lastIndexOf(".")
        const suffix = dot < 0 ? "" : path.substring(dot).toLowerCase()
        if (suffix === ".woff2")
            return "font"
        if (suffix === ".webm" || suffix === ".mp4")
            return "video"
        if (suffix === ".avif" || suffix === ".webp" || suffix === ".png"
                || suffix === ".jpg" || suffix === ".jpeg" || suffix === ".gif"
                || suffix === ".svg")
            return "image"
        return "other"
    }

    function variantFor(path) {
        const category = categoryFor(path)
        const slash = path.lastIndexOf("/")
        const name = slash < 0 ? path : path.substring(slash + 1)
        if (category.indexOf("homepage/hero/") === 0) {
            if (/^base\./i.test(name))
                return "base"
            if (/^thumb-\d+\./i.test(name))
                return "thumbnail"
            if (/^\d+\./.test(name))
                return "variation"
            return "other"
        }
        if (category === "homepage/models")
            return "model-card"
        if (category.indexOf("models/realtime") === 0)
            return "realtime-example"
        if (category.indexOf("models/about") === 0)
            return "about-clip"
        if (category === "presets/garments")
            return "garment-reference"
        if (category === "presets")
            return "preset-image"
        if (category === "fonts")
            return "font"
        return "other"
    }

    function qrcDocument() {
        const result = readDocument(Qt.resolvedUrl("../../resources/resources.qrc"))
        verify(result.status === 2, "resources.qrc read failed: " + result.status)
        return result
    }

    function manifestDocument() {
        const result = readDocument(Qt.resolvedUrl("../../resources/manifest.json"))
        verify(result.status === 2, "manifest.json read failed: " + result.status)
        return result
    }

    function test_qrc_manifest_and_asset_aliases_match() {
        const qrcResult = qrcDocument()
        const manifestResult = manifestDocument()
        if (qrcResult.status !== 2 || manifestResult.status !== 2)
            return

        const aliases = aliasesFromQrc(qrcResult.text)
        const manifest = JSON.parse(manifestResult.text)
        verify(aliases.length >= 100, "resource manifest did not declare a non-vacuous alias set")
        compare(manifest.resource_bundle.qrc, "resources/resources.qrc")
        compare(manifest.resource_bundle.prefix, "/")
        compare(manifest.resource_bundle.aliases, aliases.length)
        compare(manifest.counts.assets, manifest.assets.length)
        compare(manifest.counts.categories, manifest.categories.length)
        compare(manifest.assets.length, aliases.length)

        for (let index = 0; index < aliases.length; ++index)
            verify(aliases.indexOf(aliases[index]) === index, "duplicate qrc alias: " + aliases[index])
        for (let index = 0; index < manifest.assets.length; ++index) {
            const alias = manifest.assets[index].alias
            verify(aliases.indexOf(alias) >= 0, "manifest alias missing from qrc: " + alias)
        }

        // The manifest must cover the QRC alias set exactly, in both
        // directions, and every alias must be the bundled file path.
        const manifestAliases = []
        for (let index = 0; index < manifest.assets.length; ++index)
            manifestAliases.push(manifest.assets[index].alias)
        for (let index = 0; index < aliases.length; ++index)
            verify(manifestAliases.indexOf(aliases[index]) >= 0,
                   "qrc alias missing from the manifest: " + aliases[index])

        const entries = fileEntriesFromQrc(qrcResult.text)
        compare(entries.length, aliases.length)
        for (let index = 0; index < entries.length; ++index)
            compare(entries[index].entry, entries[index].alias,
                    "qrc alias does not match its file entry: " + entries[index].alias)
    }

    function test_manifest_asset_entries_are_self_consistent() {
        const manifestResult = manifestDocument()
        if (manifestResult.status !== 2)
            return
        const manifest = JSON.parse(manifestResult.text)

        let totalBytes = 0
        const previousPaths = []
        for (let index = 0; index < manifest.assets.length; ++index) {
            const asset = manifest.assets[index]
            compare(asset.alias, asset.path,
                    "manifest asset alias differs from its path: " + asset.path)
            compare(asset.category, categoryFor(asset.path),
                    "manifest category drift: " + asset.path)
            compare(asset.media, mediaKindFor(asset.path),
                    "manifest media kind drift: " + asset.path)
            compare(asset.variant, variantFor(asset.path),
                    "manifest variant drift: " + asset.path)
            verify(asset.bytes > 0, "manifest asset has no bytes: " + asset.path)
            verify(/^[0-9a-f]{64}$/.test(asset.sha256),
                   "manifest asset sha256 is not a lowercase hex digest: " + asset.path)
            totalBytes += asset.bytes
            previousPaths.push(asset.path)
        }
        compare(manifest.counts.bytes, totalBytes)

        // The manifest asset list must stay sorted (deterministic output).
        const sortedPaths = previousPaths.slice().sort()
        for (let index = 0; index < previousPaths.length; ++index)
            compare(previousPaths[index], sortedPaths[index],
                    "manifest assets are not sorted by path")

        // Category table must match the listed assets.
        const aggregates = {}
        for (let index = 0; index < manifest.assets.length; ++index) {
            const asset = manifest.assets[index]
            if (!aggregates[asset.category])
                aggregates[asset.category] = { count: 0, bytes: 0, media: [] }
            aggregates[asset.category].count += 1
            aggregates[asset.category].bytes += asset.bytes
            if (aggregates[asset.category].media.indexOf(asset.media) < 0)
                aggregates[asset.category].media.push(asset.media)
        }
        const declared = {}
        for (let index = 0; index < manifest.categories.length; ++index) {
            const category = manifest.categories[index]
            declared[category.name] = category
            verify(aggregates[category.name] !== undefined,
                   "manifest category is not used by any asset: " + category.name)
            if (!aggregates[category.name])
                continue
            compare(category.count, aggregates[category.name].count,
                    "manifest category count drift: " + category.name)
            compare(category.bytes, aggregates[category.name].bytes,
                    "manifest category byte total drift: " + category.name)
            const declaredMedia = category.media.slice().sort()
            const actualMedia = aggregates[category.name].media.slice().sort()
            compare(declaredMedia.join(","), actualMedia.join(","),
                    "manifest category media drift: " + category.name)
        }
        for (const name in aggregates)
            verify(declared[name] !== undefined,
                   "asset category missing from the manifest category table: " + name)
    }

    function test_known_absent_assets_stay_absent() {
        const qrcResult = qrcDocument()
        const manifestResult = manifestDocument()
        if (qrcResult.status !== 2 || manifestResult.status !== 2)
            return
        const manifest = JSON.parse(manifestResult.text)
        const aliases = aliasesFromQrc(qrcResult.text)

        verify(Array.isArray(manifest.known_absent),
               "manifest does not declare a known_absent list")
        if (!Array.isArray(manifest.known_absent))
            return
        const declared = []
        for (let index = 0; index < manifest.known_absent.length; ++index) {
            const entry = manifest.known_absent[index]
            verify(typeof entry.path === "string" && entry.path.length > 0,
                   "known-absent entry has no path")
            verify(typeof entry.label === "string" && entry.label.length > 0,
                   "known-absent entry has no label: " + entry.path)
            verify(typeof entry.reason === "string" && entry.reason.length > 0,
                   "known-absent entry has no reason: " + entry.path)
            declared.push(entry.path)
        }
        for (let index = 0; index < root.knownAbsentPaths.length; ++index)
            verify(declared.indexOf(root.knownAbsentPaths[index]) >= 0,
                   "manifest does not declare the known-absent asset: "
                   + root.knownAbsentPaths[index])

        // A known-absent asset must not be bundled, registered or listed.
        for (let index = 0; index < root.knownAbsentPaths.length; ++index) {
            const absent = root.knownAbsentPaths[index]
            verify(aliases.indexOf(absent) < 0,
                   "known-absent asset is registered in the QRC: " + absent)
            for (let assetIndex = 0; assetIndex < manifest.assets.length; ++assetIndex) {
                const asset = manifest.assets[assetIndex]
                verify(asset.path !== absent && asset.alias !== absent,
                       "known-absent asset is listed in the manifest: " + absent)
            }
        }
    }

    function test_registered_qml_qrc_references_resolve() {
        const qrcResult = qrcDocument()
        const qmldirResult = readDocument(Qt.resolvedUrl("../../qml/qmldir"))
        verify(qrcResult.status === 2, "resources.qrc read failed: " + qrcResult.status)
        verify(qmldirResult.status === 2, "qml/qmldir read failed: " + qmldirResult.status)
        if (qrcResult.status !== 2 || qmldirResult.status !== 2)
            return

        const aliases = aliasesFromQrc(qrcResult.text)
        const sourcePaths = []
        const lines = qmldirResult.text.split(/\r?\n/)
        for (let index = 0; index < lines.length; ++index) {
            const line = lines[index].trim()
            if (line.length === 0 || line.charAt(0) === "#")
                continue
            const parts = line.split(/\s+/)
            const relativePath = parts[parts.length - 1]
            if (relativePath.indexOf(".qml") > 0)
                sourcePaths.push(relativePath)
        }
        verify(sourcePaths.length >= 100, "qml/qmldir did not register a non-vacuous source set")

        let referenceCount = 0
        const uniqueReferences = []
        for (let index = 0; index < sourcePaths.length; ++index) {
            const sourceResult = readDocument(Qt.resolvedUrl("../../qml/" + sourcePaths[index]))
            verify(sourceResult.status === 2, "registered QML source is unreadable: " + sourcePaths[index])
            if (sourceResult.status !== 2)
                continue
            const references = referencesFromSource(sourceResult.text)
            referenceCount += references.length
            for (let referenceIndex = 0; referenceIndex < references.length; ++referenceIndex) {
                const reference = references[referenceIndex]
                if (uniqueReferences.indexOf(reference) < 0)
                    uniqueReferences.push(reference)
                verify(referenceIsSafe(reference),
                       "unsafe qrc reference in " + sourcePaths[index] + ": " + reference)
                verify(referenceExists(reference, aliases),
                       "unresolved qrc reference in " + sourcePaths[index] + ": " + reference)
                const alias = aliasFor(reference)
                for (let absentIndex = 0; absentIndex < root.knownAbsentPaths.length; ++absentIndex)
                    verify(alias.indexOf(root.knownAbsentPaths[absentIndex]) < 0,
                           "production QML references the known-absent asset: " + reference)
            }
        }
        verify(referenceCount >= 30, "registered QML contained too few qrc references")
        verify(uniqueReferences.length >= 25, "registered QML contained too few distinct qrc references")
    }

    function test_generated_hero_media_urls_resolve() {
        const qrcResult = qrcDocument()
        if (qrcResult.status !== 2)
            return
        const aliases = aliasesFromQrc(qrcResult.text)
        const heroComponent = Qt.createComponent("../../qml/home/HeroShowcase.qml")
        compare(heroComponent.status, Component.Ready, String(heroComponent.errorString()))
        if (heroComponent.status !== Component.Ready)
            return
        const hero = createTemporaryObject(heroComponent, root, { playing: false })
        verify(hero !== null)
        if (hero === null)
            return

        const generatedUrls = []
        for (const useCase of hero.useCases) {
            for (const clip of useCase.clips) {
                generatedUrls.push(String(clip.source))
                generatedUrls.push(String(clip.poster))
                if (String(clip.thumb).length > 0)
                    generatedUrls.push(String(clip.thumb))
            }
        }
        verify(generatedUrls.length >= 90, "hero showcase generated too few media URLs")
        for (let index = 0; index < generatedUrls.length; ++index) {
            verify(referenceIsSafe(generatedUrls[index]),
                   "generated hero media URL is unsafe: " + generatedUrls[index])
            verify(referenceExists(generatedUrls[index], aliases),
                   "generated hero media URL is not declared: " + generatedUrls[index])
        }
        hero.destroy()
    }

    function test_registry_media_urls_resolve() {
        const qrcResult = qrcDocument()
        if (qrcResult.status !== 2)
            return
        const aliases = aliasesFromQrc(qrcResult.text)
        const registryPaths = ["../../qml/workspace/LucyRegistry.qml",
                               "../../qml/workspace/RestyleRegistry.qml",
                               "../../qml/workspace/TryOnRegistry.qml"]
        let referenceCount = 0
        for (let index = 0; index < registryPaths.length; ++index) {
            const registryComponent = Qt.createComponent(registryPaths[index])
            compare(registryComponent.status, Component.Ready, String(registryComponent.errorString()))
            if (registryComponent.status !== Component.Ready)
                continue
            const registry = createTemporaryObject(registryComponent, root)
            verify(registry !== null)
            if (registry === null)
                continue
            const references = []
            collectQrcStrings(registry.registry, references)
            verify(references.length > 0, "registry exposed no qrc media references: " + registryPaths[index])
            referenceCount += references.length
            for (let referenceIndex = 0; referenceIndex < references.length; ++referenceIndex) {
                verify(referenceIsSafe(references[referenceIndex]),
                       "registry media URL is unsafe: " + references[referenceIndex])
                verify(referenceExists(references[referenceIndex], aliases),
                       "registry media URL is not declared: " + references[referenceIndex])
            }
            registry.destroy()
        }
        verify(referenceCount >= 50, "registries exposed too few qrc media references")
    }
}
