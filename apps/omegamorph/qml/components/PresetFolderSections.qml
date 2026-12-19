import OmegaMorph
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Item {
    id: root

    property var model: null
    property var presets: []
    property var folders: []
    property string family: "all"
    property string selectedPresetId: ""
    property bool readOnly: false
    property bool compact: false
    property bool collapsible: true
    property bool hideEmptyFolders: true
    property bool showFolderActions: true
    property bool showCreateAction: false
    property var sectionData: []
    readonly property bool hasSections: sectionData.length > 0
    property var expandedState: ({})

    readonly property var effectiveModel: root.model !== null && root.model !== undefined ? root.model : root.presets

    signal presetActivated(var presetValue)
    signal openRequested(string presetId)
    signal editRequested(string presetId)
    signal testRequested(string presetId)
    signal deleteRequested(string presetId)
    signal createRequested()
    signal createFolderRequested()
    signal renameFolderRequested(string folderId, string folderName)
    signal deleteFolderRequested(string folderId, string folderName)

    function itemAt(index) {
        var source = root.effectiveModel
        if (source === null || source === undefined)
            return null
        if (typeof source.get === "function") {
            var entry = source.get(index)
            if (entry !== undefined && entry !== null && typeof entry !== "number")
                return entry
        }
        if (source.length !== undefined) {
            const item = source[index]
            return item === undefined ? null : item
        }
        return null
    }

    function itemCount() {
        var source = root.effectiveModel
        if (source === null || source === undefined)
            return 0
        if (source.length !== undefined)
            return source.length
        if (source.count !== undefined)
            return source.count
        if (typeof source.rowCount === "function")
            return source.rowCount()
        return 0
    }

    function entryValue(entry, names, fallback) {
        if (entry === null || entry === undefined)
            return fallback
        for (var index = 0; index < names.length; ++index) {
            var value = entry[names[index]]
            if (value !== undefined && value !== null)
                return value
        }
        return fallback
    }

    function matchesFamily(entry) {
        if (root.family === "all" || root.family.length === 0)
            return true
        var entryFamily = String(root.entryValue(entry, ["modelFamily", "model", "family"], ""))
        return entryFamily === root.family
    }

    function rebuildSections() {
        var unfiled = []
        var byFolder = ({})
        var knownFolders = ({})
        var folderList = root.folders || []
        for (var folderIndex = 0; folderIndex < folderList.length; ++folderIndex) {
            var folder = folderList[folderIndex]
            var folderId = String(folder.id || "")
            if (folderId.length === 0)
                continue
            var folderFamily = String(folder.modelFamily || folder.family || "")
            if (root.family !== "all" && folderFamily.length > 0 && folderFamily !== root.family)
                continue
            knownFolders[folderId] = true
            byFolder[folderId] = []
        }
        var count = root.itemCount()
        for (var index = 0; index < count; ++index) {
            var entry = root.itemAt(index)
            if (!root.matchesFamily(entry))
                continue
            var entryFolder = String(root.entryValue(entry, ["folderId", "folder"], ""))
            if (entryFolder.length > 0 && knownFolders[entryFolder] === true)
                byFolder[entryFolder].push(entry)
            else
                unfiled.push(entry)
        }
        var nextSections = []
        if (unfiled.length > 0 || !root.hideEmptyFolders) {
            nextSections.push({
                key: "default",
                folderId: "",
                name: qsTr("GENERAL"),
                items: unfiled
            })
        }
        for (var nextIndex = 0; nextIndex < folderList.length; ++nextIndex) {
            var nextFolder = folderList[nextIndex]
            var nextId = String(nextFolder.id || "")
            if (knownFolders[nextId] !== true)
                continue
            var items = byFolder[nextId]
            if (items.length === 0 && root.hideEmptyFolders)
                continue
            nextSections.push({
                key: nextId,
                folderId: nextId,
                name: String(nextFolder.name || qsTr("FOLDER")),
                items: items
            })
        }
        root.sectionData = nextSections
    }

    function isExpanded(key) {
        return root.expandedState[key] !== false
    }

    function toggleExpanded(key) {
        if (!root.collapsible)
            return
        var next = ({})
        for (var propertyName in root.expandedState)
            next[propertyName] = root.expandedState[propertyName]
        next[key] = !root.isExpanded(key)
        root.expandedState = next
    }

    implicitWidth: Metrics.contentWidth
    implicitHeight: sectionsColumn.implicitHeight

    Component.onCompleted: {
        root.modelChanged.connect(root.rebuildSections)
        root.presetsChanged.connect(root.rebuildSections)
        root.foldersChanged.connect(root.rebuildSections)
        root.familyChanged.connect(root.rebuildSections)
        root.hideEmptyFoldersChanged.connect(root.rebuildSections)
        root.rebuildSections()
    }

    Connections {
        target: root.model

        function onCountChanged() {
            root.rebuildSections()
        }

        function onLibraryChanged() {
            root.rebuildSections()
        }

        function onFilterChanged() {
            root.rebuildSections()
        }
    }

    ColumnLayout {
        id: sectionsColumn

        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        spacing: Metrics.spacingXl

        RowLayout {
            visible: root.showFolderActions && !root.readOnly
            Layout.fillWidth: true

            Text {
                Layout.fillWidth: true
                text: qsTr("FOLDERS")
                color: Colors.mutedForeground
                font: Theme.fontCaption
                elide: Text.ElideRight
                textFormat: Text.PlainText
            }

            Button {
                id: newFolderButton

                Layout.minimumHeight: Platform.mobile ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
                text: qsTr("NEW FOLDER")
                Accessible.role: Accessible.Button
                Accessible.name: qsTr("CREATE A PRESET FOLDER")
                Keys.onReturnPressed: function(event) {
                    if (!event.isAutoRepeat && newFolderButton.enabled)
                        newFolderButton.clicked();
                    event.accepted = newFolderButton.enabled;
                }
                Keys.onEnterPressed: function(event) {
                    if (!event.isAutoRepeat && newFolderButton.enabled)
                        newFolderButton.clicked();
                    event.accepted = newFolderButton.enabled;
                }
                onClicked: root.createFolderRequested()
            }
        }

        Repeater {
            model: root.sectionData

            Layout.fillWidth: true

            ColumnLayout {
                id: section

                required property var modelData
                required property int index

                Layout.fillWidth: true
                spacing: Metrics.spacingMd

                RowLayout {
                    Layout.fillWidth: true
                    spacing: Metrics.spacingSm

                    Button {
                        id: sectionToggle

                        Layout.fillWidth: true
                        Layout.preferredHeight: Platform.mobile ? Metrics.minimumTouchTarget : Metrics.buttonHeight
                        enabled: root.collapsible
                        Accessible.role: Accessible.Button
                        Accessible.expandable: root.collapsible
                        Accessible.expanded: root.collapsible && root.isExpanded(section.modelData.key)
                        Accessible.name: qsTr("%1, %2 PRESETS, %3").arg(section.modelData.name).arg(section.modelData.items.length).arg(root.isExpanded(section.modelData.key) ? qsTr("EXPANDED") : qsTr("COLLAPSED"))
                        Keys.onReturnPressed: function(event) {
                            if (!event.isAutoRepeat && sectionToggle.enabled)
                                sectionToggle.clicked();
                            event.accepted = sectionToggle.enabled;
                        }
                        Keys.onEnterPressed: function(event) {
                            if (!event.isAutoRepeat && sectionToggle.enabled)
                                sectionToggle.clicked();
                            event.accepted = sectionToggle.enabled;
                        }
                        onClicked: root.toggleExpanded(section.modelData.key)

                        background: Rectangle {
                            radius: Metrics.radiusSm
                            color: sectionToggle.hovered ? Colors.mutedSurface : Colors.transparent
                            border.width: sectionToggle.activeFocus ? Metrics.focusRingWidth : 0
                            border.color: Colors.foreground
                        }

                        contentItem: RowLayout {
                            spacing: Metrics.spacingSm

                            Text {
                                text: root.collapsible ? root.isExpanded(section.modelData.key) ? "⌄" : "›" : ""
                                color: Colors.mutedForeground
                                font: Theme.fontTitle
                                Layout.preferredWidth: Metrics.iconSm
                                horizontalAlignment: Text.AlignHCenter
                                Accessible.ignored: true
                                textFormat: Text.PlainText
                            }

                            Text {
                                Layout.fillWidth: true
                                text: section.modelData.name
                                color: Colors.mutedForeground
                                font: Theme.fontCaption
                                elide: Text.ElideRight
                                textFormat: Text.PlainText
                                Accessible.ignored: true
                            }

                            Text {
                                text: String(section.modelData.items.length)
                                color: Colors.mutedForeground
                                font: Theme.fontSmall
                                Accessible.ignored: true
                                textFormat: Text.PlainText
                            }
                        }
                    }

                    Button {
                        id: folderActionsButton

                        visible: root.showFolderActions && !root.readOnly && section.modelData.folderId.length > 0
                        Layout.preferredWidth: Platform.mobile ? Metrics.minimumTouchTarget : Metrics.inputHeightCompact
                        Layout.preferredHeight: Platform.mobile ? Metrics.minimumTouchTarget : Metrics.inputHeightCompact
                        text: "⋮"
                        Accessible.role: Accessible.Button
                        Accessible.name: qsTr("ACTIONS FOR %1 FOLDER").arg(section.modelData.name)
                        Accessible.expandable: true
                        Accessible.expanded: folderMenu.opened
                        Keys.onReturnPressed: function(event) {
                            if (!event.isAutoRepeat && folderActionsButton.enabled)
                                folderActionsButton.clicked();
                            event.accepted = folderActionsButton.enabled;
                        }
                        Keys.onEnterPressed: function(event) {
                            if (!event.isAutoRepeat && folderActionsButton.enabled)
                                folderActionsButton.clicked();
                            event.accepted = folderActionsButton.enabled;
                        }
                        onClicked: folderMenu.open()

                        background: Rectangle {
                            radius: Metrics.radiusSm
                            color: parent.down || parent.hovered ? Colors.secondary : Colors.transparent
                            border.width: parent.activeFocus ? Metrics.focusRingWidth : 0
                            border.color: Colors.foreground
                        }

                        contentItem: Text {
                            text: parent.text
                            color: Colors.mutedForeground
                            font: Theme.fontTitle
                            horizontalAlignment: Text.AlignHCenter
                            verticalAlignment: Text.AlignVCenter
                            Accessible.ignored: true
                            textFormat: Text.PlainText
                        }

                        Menu {
                            id: folderMenu

                            MenuItem {
                                height: Math.max(implicitHeight, Platform.mobile ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin)
                                text: qsTr("RENAME")
                                Accessible.role: Accessible.MenuItem
                                Accessible.name: text
                                onTriggered: root.renameFolderRequested(section.modelData.folderId, section.modelData.name)
                            }

                            MenuItem {
                                height: Math.max(implicitHeight, Platform.mobile ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin)
                                text: qsTr("DELETE")
                                Accessible.role: Accessible.MenuItem
                                Accessible.name: text
                                onTriggered: root.deleteFolderRequested(section.modelData.folderId, section.modelData.name)
                            }
                        }
                    }
                }

                PresetGrid {
                    Layout.fillWidth: true
                    visible: !root.collapsible || root.isExpanded(section.modelData.key)
                    presets: !root.collapsible || root.isExpanded(section.modelData.key) ? section.modelData.items : []
                    compact: root.compact
                    readOnly: root.readOnly
                    selectedPresetId: root.selectedPresetId
                    showSearch: false
                    showTabs: false
                    showModelFilter: false
                    showActions: true
                    showCreateAction: root.showCreateAction && section.index === 0 && root.sectionData.length === 1
                    onPresetActivated: function(presetValue) {
                        root.presetActivated(presetValue)
                    }
                    onOpenRequested: function(presetId) {
                        root.openRequested(presetId)
                    }
                    onEditRequested: function(presetId) {
                        root.editRequested(presetId)
                    }
                    onTestRequested: function(presetId) {
                        root.testRequested(presetId)
                    }
                    onDeleteRequested: function(presetId) {
                        root.deleteRequested(presetId)
                    }
                    onCreateRequested: root.createRequested()
                }
            }
        }

        Text {
            visible: root.sectionData.length === 0
            Layout.fillWidth: true
            Layout.preferredHeight: Metrics.emptyStateHeight
            text: qsTr("NO PRESETS IN THIS VIEW.")
            color: Colors.mutedForeground
            font: Theme.fontBody
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
            wrapMode: Text.Wrap
            textFormat: Text.PlainText
        }
    }
}
