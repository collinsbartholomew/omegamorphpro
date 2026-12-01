pragma Singleton
import QtQuick

// Test-local stand-in for the C++ PresetModel singleton.
//
// Sync contract parity with src/models/PresetModel.cpp: presets created here are
// local-only (serverId "", syncState "local"). requestServerSync/requestServerDelete
// only emit intent signals (characterCreateRequested/characterUpdateRequested/
// characterDeleteRequested); they never flip syncState to "synced" because the
// C++ signal-to-API-server sync loop is intentionally a Stage 4 deliverable.
// Tests must assert those pending signals, never fake server success.
QtObject {
    id: root

    property int builtInCount: builtinEntries.length
    property int userCount: userEntries.length
    property int totalCount: builtinEntries.length + userEntries.length
    property int count: filteredEntries().length
    property int filteredCount: count
    property bool loaded: true
    property string activeTab: "builtin"
    property alias tab: root.activeTab
    property string searchText: ""
    property string modelFilter: "all"
    property string folderFilter: "all"
    property string selectedPresetId: ""
    property string lastError: ""
    property string storagePath: ""
    property var availableModels: ["lucy", "lucy-restyle", "lucy-vton"]
    property var folders: []
    property var builtinEntries: [
        {
            id: "builtin-lucy-clean",
            name: "Clean studio look",
            prompt: "Keep the framing and smooth out background noise in the scene.",
            model: "lucy",
            folderId: "",
            folderName: "",
            favorite: false,
            isBuiltIn: true,
            serverId: "",
            syncState: "local",
            localChanges: false,
            versions: []
        },
        {
            id: "builtin-vton-denim",
            name: "Denim jacket swap",
            prompt: "Replace the upper garment with the reference denim jacket.",
            model: "lucy-vton",
            folderId: "",
            folderName: "",
            favorite: true,
            isBuiltIn: true,
            serverId: "",
            syncState: "local",
            localChanges: false,
            versions: []
        }
    ]
    property var userEntries: [
        {
            id: "user-local-preset",
            name: "Local test preset",
            prompt: "Local-only preset used to verify honest sync intent.",
            model: "lucy",
            folderId: "",
            folderName: "",
            favorite: false,
            isBuiltIn: false,
            serverId: "",
            syncState: "local",
            localChanges: true,
            versions: []
        }
    ]
    property var selectedPreset: selectedPresetId.length > 0 ? presetById(selectedPresetId) : null

    // Intent signals mirrored from PresetModel; consumed by tests to prove the
    // QML layer requests server work without performing it.
    signal characterCreateRequested(string localId, var payload)
    signal characterUpdateRequested(string localId, string serverId, var payload)
    signal characterDeleteRequested(string localId, string serverId)
    signal libraryChanged()
    signal filterChanged()
    signal presetAdded(string id)
    signal presetUpdated(string id)
    signal presetRemoved(string id)

    property var createRequests: []
    property var updateRequests: []
    property var deleteRequests: []

    onSelectedPresetIdChanged: selectedPresetChanged()

    function allEntries() {
        return builtinEntries.concat(userEntries)
    }

    function filteredEntries() {
        const query = searchText.trim().toLowerCase()
        return allEntries().filter(function(entry) {
            if (activeTab === "builtin" && !entry.isBuiltIn)
                return false
            if ((activeTab === "mine" || activeTab === "user") && entry.isBuiltIn)
                return false
            if (modelFilter !== "all" && entry.model !== modelFilter)
                return false
            if ((folderFilter === "none" || folderFilter === "ungrouped") && entry.folderId.length > 0)
                return false
            if (folderFilter !== "all" && folderFilter !== "none" && folderFilter !== "ungrouped" && entry.folderId !== folderFilter)
                return false
            if (query.length === 0)
                return true
            const haystack = [entry.name, entry.prompt, entry.note].join(" ").toLowerCase()
            return haystack.indexOf(query) >= 0
        })
    }

    function load() {
        loaded = true
        loadedChanged()
        return true
    }

    function persist() {
        return true
    }

    function get(index) {
        const entries = filteredEntries()
        return index >= 0 && index < entries.length ? entries[index] : {}
    }

    function presetById(id) {
        const entries = allEntries()
        for (let i = 0; i < entries.length; ++i) {
            if (entries[i].id === String(id))
                return entries[i]
        }
        return {}
    }

    function getById(id) {
        return presetById(id)
    }

    function indexOfId(id) {
        const entries = filteredEntries()
        for (let i = 0; i < entries.length; ++i) {
            if (entries[i].id === String(id))
                return i
        }
        return -1
    }

    function containsPreset(id) {
        const entries = allEntries()
        for (let i = 0; i < entries.length; ++i) {
            if (entries[i].id === String(id))
                return true
        }
        return false
    }

    function selectPreset(id) {
        if (!containsPreset(id))
            return false
        selectedPresetId = String(id)
        return true
    }

    function select(index) {
        const entry = get(index)
        if (!entry || entry.id === undefined)
            return false
        selectedPresetId = String(entry.id)
        return true
    }

    function clearSelection() {
        selectedPresetId = ""
    }

    function nextUserId() {
        return "user-preset-" + (userEntries.length + 1)
    }

    function createPreset(fields) {
        const values = fields || ({})
        const name = String(values.name !== undefined ? values.name : "").trim().substring(0, 200)
        const prompt = String(values.prompt !== undefined ? values.prompt : "").trim().substring(0, 5000)
        const image = String(values.imageUrl !== undefined ? values.imageUrl
                : values.image !== undefined ? values.image
                : values.referenceImage !== undefined ? values.referenceImage : "")
        if (name.length === 0 || (prompt.length === 0 && image.length === 0)) {
            lastError = "A preset needs a name and a prompt or image"
            return ""
        }
        const family = String(values.modelFamily !== undefined ? values.modelFamily
                : values.model !== undefined ? values.model : "lucy")
        const folderId = String(values.folderId !== undefined ? values.folderId : "").trim()
        if (folderId.length > 0 && !folders.some(function(folder) { return folder.id === folderId })) {
            lastError = "Preset folder does not exist"
            return ""
        }
        const entry = {
            id: nextUserId(),
            name: name,
            prompt: prompt,
            shortPrompt: String(values.shortPrompt !== undefined ? values.shortPrompt : values.description || ""),
            imageUrl: image,
            thumbnailUrl: String(values.thumbnailUrl || ""),
            generatedThumbnailUrl: String(values.generatedThumbnailUrl || ""),
            model: family,
            modelFamily: family,
            family: family,
            mode: String(values.mode || ""),
            kind: String(values.kind || "user"),
            source: "user",
            folderId: folderId,
            folderName: String(values.folderName || ""),
            visibility: String(values.visibility || "private"),
            note: String(values.note || ""),
            enhance: values.enhance !== undefined ? Boolean(values.enhance) : true,
            published: values.published === true,
            favorite: values.isFavorite === true || values.is_favorite === true,
            isFavorite: values.isFavorite === true || values.is_favorite === true,
            isBuiltIn: false,
            currentVersion: 1,
            serverId: "",
            syncState: "local",
            localChanges: false,
            versions: []
        }
        const next = userEntries.slice()
        next.push(entry)
        userEntries = next
        lastError = ""
        countChanged()
        libraryChanged()
        if (values.select === true)
            selectPreset(entry.id)
        presetAdded(entry.id)
        return entry.id
    }

    function addCustom(name, prompt, model, folderId, folderName) {
        return createPreset({
            name: name,
            prompt: prompt,
            model: model,
            folderId: folderId === undefined ? "" : folderId,
            folderName: folderName === undefined ? "" : folderName
        })
    }

    function updatePreset(id, changes) {
        const entries = userEntries
        for (let i = 0; i < entries.length; ++i) {
            if (entries[i].id === String(id)) {
                const next = entries.slice()
                const updated = {}
                for (const key in next[i])
                    updated[key] = next[i][key]
                for (const key in changes)
                    updated[key] = changes[key]
                if (updated.syncState === "synced" && updated.serverId.length > 0)
                    updated.localChanges = true
                updated.syncState = updated.serverId.length > 0 ? "local_changes" : "local"
                next[i] = updated
                userEntries = next
                libraryChanged()
                return true
            }
        }
        return false
    }

    function renamePreset(id, name) {
        return updatePreset(id, { name: String(name) })
    }

    function removePreset(id) {
        const next = userEntries.filter(function(entry) { return entry.id !== String(id) })
        if (next.length === userEntries.length)
            return false
        userEntries = next
        if (selectedPresetId === String(id))
            selectedPresetId = ""
        countChanged()
        libraryChanged()
        return true
    }

    function setFolder(id, folderId) {
        const folder = folders.filter(function(entry) { return entry.id === String(folderId) })[0]
        return updatePreset(id, {
            folderId: String(folderId),
            folderName: folder ? String(folder.name) : ""
        })
    }

    function setFavorite(id, favorite) {
        return updatePreset(id, { favorite: favorite === true })
    }

    function versionsForPreset(id) {
        const entry = presetById(id)
        return entry && entry.versions !== undefined ? entry.versions : []
    }

    function createVersion(id) {
        const versions = versionsForPreset(id)
        const version = versions.length + 1
        const next = versions.concat([{
            version: version,
            createdAt: "2026-11-24T00:00:00Z",
            prompt: String(presetById(id).prompt || "")
        }])
        updatePreset(id, { versions: next })
        return version
    }

    function rollback(id, version) {
        const versions = versionsForPreset(id)
        for (let i = 0; i < versions.length; ++i) {
            if (versions[i].version === version) {
                updatePreset(id, { prompt: versions[i].prompt })
                return true
            }
        }
        return false
    }

    function createFolder(name) {
        const folder = { id: "folder-" + (folders.length + 1), name: String(name), presetCount: 0 }
        const next = folders.concat([folder])
        folders = next
        libraryChanged()
        return folder.id
    }

    function renameFolder(id, name) {
        let changed = false
        const next = folders.map(function(folder) {
            if (folder.id === String(id)) {
                changed = true
                return { id: folder.id, name: String(name), presetCount: folder.presetCount }
            }
            return folder
        })
        if (changed)
            folders = next
        return changed
    }

    function deleteFolder(id) {
        const next = folders.filter(function(folder) { return folder.id !== String(id) })
        if (next.length === folders.length)
            return false
        folders = next
        libraryChanged()
        return true
    }

    function serverCharacterCreatePayload(id) {
        const entry = presetById(id)
        if (!entry || entry.isBuiltIn || String(entry.name).length === 0)
            return {}
        return {
            local_id: String(id),
            name: String(entry.name),
            prompt: String(entry.prompt),
            model: String(entry.model),
            ignore_timestamps: true
        }
    }

    function serverCharacterUpdatePayload(id) {
        return serverCharacterCreatePayload(id)
    }

    // Honest sync intent: emits the create/update request the C++ layer would
    // forward to ApiClient. Does not mutate syncState; nothing here claims a
    // server round-trip happened.
    function requestServerSync(id) {
        const entry = presetById(id)
        if (!entry || entry.isBuiltIn)
            return false
        if (String(entry.serverId).length === 0) {
            const payload = serverCharacterCreatePayload(id)
            if (Object.keys(payload).length === 0)
                return false
            createRequests.push({ id: String(id), payload: payload })
            characterCreateRequested(String(id), payload)
            return true
        }
        const payload = serverCharacterUpdatePayload(id)
        updateRequests.push({ id: String(id), serverId: String(entry.serverId), payload: payload })
        characterUpdateRequested(String(id), String(entry.serverId), payload)
        return true
    }

    function requestServerDelete(id) {
        const entry = presetById(id)
        if (!entry || String(entry.serverId).length === 0)
            return false
        deleteRequests.push({ id: String(id), serverId: String(entry.serverId) })
        characterDeleteRequested(String(id), String(entry.serverId))
        return true
    }

    function linkServerCharacter(localId, character) {
        return updatePreset(localId, {
            serverId: String(character && character.id !== undefined ? character.id : ""),
            syncState: "local_changes",
            localChanges: true
        })
    }

    function markServerCharacterMissing(serverId) {
        const entries = userEntries
        for (let i = 0; i < entries.length; ++i) {
            if (entries[i].serverId === String(serverId)) {
                updatePreset(entries[i].id, { syncState: "missing" })
                return true
            }
        }
        return false
    }

    function confirmServerCharacterDeleted(serverId) {
        const entries = userEntries
        for (let i = 0; i < entries.length; ++i) {
            if (entries[i].serverId === String(serverId))
                return removePreset(entries[i].id)
        }
        return false
    }

    function setActiveTab(tab) {
        if (tab !== "builtin" && tab !== "mine" && tab !== "user" && tab !== "all")
            return false
        if (activeTab === tab)
            return true
        activeTab = tab
        activeTabChanged()
        return true
    }

    function setSearchText(text) {
        searchText = String(text)
        return true
    }

    function setModelFilter(family) {
        modelFilter = String(family)
        return true
    }

    function setFolderFilter(folderId) {
        folderFilter = String(folderId)
        return true
    }

    function setSelectedPresetId(id) {
        selectedPresetId = String(id)
    }
}
