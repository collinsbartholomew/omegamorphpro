import OmegaMorph
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Item {
    id: root

    property var model: null
    property var presets: []
    property string searchText: ""
    property string activeTab: "all"
    property string modelFilter: "all"
    property string selectedPresetId: ""
    property bool busy: false
    property bool compact: false
    property bool readOnly: false
    property bool showSearch: true
    property bool showTabs: true
    property bool showModelFilter: false
    property bool showActions: true
    property bool showCreateAction: false
    property int minimumTileWidth: compact ? 92 : 220
    property int maximumColumns: compact ? 4 : 3
    // Set to 0 to restore an unbounded, fully expanded grid.
    property int maximumVisibleRows: compact ? 4 : 6
    property int spacing: compact ? Metrics.spacingMd : Metrics.spacingLg
    property int focusRequestSerial: 0
    property alias currentIndex: grid.currentIndex

    readonly property var effectiveModel: root.model !== null && root.model !== undefined ? root.model : root.presets
    readonly property int columnCount: Math.max(1, Math.min(root.maximumColumns, Math.floor((width + root.spacing) / (root.minimumTileWidth + root.spacing))))
    readonly property real tileWidth: Math.floor((width - root.spacing * (root.columnCount - 1)) / root.columnCount)
    readonly property real tileHeight: Math.ceil(root.tileWidth * (root.compact ? 1 : 9 / 16)) + 20 + Metrics.spacingMd + (root.compact ? 30 : Metrics.spacing3xl)
    readonly property var modelOptions: root.availableModelOptions()
    readonly property real targetHeight: Platform.mobile ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin
    readonly property int rowCount: Math.ceil(grid.count / root.columnCount)
    readonly property real fullGridHeight: root.rowCount > 0 ? root.rowCount * root.tileHeight + (root.rowCount - 1) * root.spacing : 0
    readonly property real boundedGridHeight: root.maximumVisibleRows > 0 ? root.maximumVisibleRows * root.tileHeight + Math.max(0, root.maximumVisibleRows - 1) * root.spacing : 0

    signal presetActivated(var presetValue)
    signal openRequested(string presetId)
    signal editRequested(string presetId)
    signal testRequested(string presetId)
    signal deleteRequested(string presetId)
    signal createRequested()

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

    function entryId(entry) {
        if (entry === null || entry === undefined)
            return ""
        if (entry.presetId !== undefined && entry.presetId !== null)
            return String(entry.presetId)
        if (entry.id !== undefined && entry.id !== null)
            return String(entry.id)
        return ""
    }

    function availableModelOptions() {
        if (root.model !== null && root.model !== undefined && root.model.availableModels !== undefined && root.model.availableModels.length > 0)
            return ["all"].concat(root.model.availableModels)
        return ["all", "lucy", "lucy-restyle", "lucy-vton"]
    }

    function modelLabel(family) {
        if (family === "all")
            return qsTr("ALL MODELS")
        if (family === "lucy")
            return qsTr("LUCY")
        if (family === "lucy-restyle")
            return qsTr("LUCY RESTYLE")
        if (family === "lucy-vton")
            return qsTr("LUCY TRY-ON")
        return family
    }

    function selectTab(tab) {
        root.activeTab = tab
        if (root.model !== null && root.model !== undefined) {
            if (typeof root.model.setActiveTab === "function")
                root.model.setActiveTab(tab)
            else if (root.model.activeTab !== undefined)
                root.model.activeTab = tab
        }
    }

    function selectModel(family) {
        root.modelFilter = family
        if (root.model !== null && root.model !== undefined) {
            if (typeof root.model.setModelFilter === "function")
                root.model.setModelFilter(family)
            else if (root.model.modelFilter !== undefined)
                root.model.modelFilter = family
        }
    }

    function clearSearch() {
        root.searchText = ""
        searchField.text = ""
        searchField.forceActiveFocus()
    }

    function navigateFrom(index, offset) {
        var target = Math.max(0, Math.min(grid.count - 1, index + offset))
        focusIndex(target)
    }

    function navigateVertically(index, offset) {
        var target = index + offset
        if (target >= 0 && target < grid.count)
            focusIndex(target)
    }

    function focusInstantiatedTile(index, requestSerial, retriesRemaining) {
        if (root === null || grid === null || requestSerial !== root.focusRequestSerial || grid.currentIndex !== index || index < 0 || index >= grid.count)
            return
        var tile = grid.itemAtIndex(index)
        if (tile === null && grid.currentItem !== null && grid.currentItem.index === index)
            tile = grid.currentItem
        if (tile !== null) {
            tile.forceActiveFocus()
            return
        }
        if (retriesRemaining > 0) {
            Qt.callLater(function() {
                if (root === null || grid === null || requestSerial !== root.focusRequestSerial || grid.currentIndex !== index)
                    return
                grid.positionViewAtIndex(index, GridView.Contain)
                grid.forceLayout()
                root.focusInstantiatedTile(index, requestSerial, retriesRemaining - 1)
            })
        }
    }

    function focusIndex(index) {
        if (index < 0 || index >= grid.count)
            return
        var requestSerial = ++root.focusRequestSerial
        grid.currentIndex = index
        grid.positionViewAtIndex(index, GridView.Contain)
        grid.forceLayout()
        root.focusInstantiatedTile(index, requestSerial, 2)
    }

    function activateEntry(entry, index) {
        grid.currentIndex = index
        var id = root.entryId(entry)
        if (root.model !== null && root.model !== undefined && id.length > 0 && typeof root.model.selectPreset === "function")
            root.model.selectPreset(id)
        root.presetActivated(entry)
        root.openRequested(id)
    }

    function synchronizeModel() {
        if (root.model === null || root.model === undefined)
            return
        if (root.model.searchText !== undefined && String(root.model.searchText) !== root.searchText) {
            root.searchText = String(root.model.searchText)
            searchField.text = root.searchText
        }
        if (root.model.activeTab !== undefined && String(root.model.activeTab) !== root.activeTab)
            root.activeTab = String(root.model.activeTab)
        if (root.model.modelFilter !== undefined && String(root.model.modelFilter) !== root.modelFilter)
            root.modelFilter = String(root.model.modelFilter)
        if (root.model.selectedPresetId !== undefined)
            root.selectedPresetId = String(root.model.selectedPresetId)
    }

    implicitWidth: Metrics.contentWidth
    implicitHeight: layout.implicitHeight

    onSearchTextChanged: {
        if (root.model !== null && root.model !== undefined) {
            if (typeof root.model.setSearchText === "function")
                root.model.setSearchText(root.searchText)
            else if (root.model.searchText !== undefined && root.model.searchText !== root.searchText)
                root.model.searchText = root.searchText
        }
    }
    onModelChanged: {
        root.focusRequestSerial += 1
        synchronizeModel()
    }
    onModelFilterChanged: modelCombo.currentIndex = Math.max(0, root.modelOptions.indexOf(root.modelFilter))
    Component.onCompleted: synchronizeModel()

    Connections {
        target: root.model

        function onSearchTextChanged() {
            root.synchronizeModel()
        }

        function onActiveTabChanged() {
            root.synchronizeModel()
        }

        function onModelFilterChanged() {
            root.synchronizeModel()
        }

        function onSelectedPresetChanged() {
            root.synchronizeModel()
        }
    }

    ColumnLayout {
        id: layout

        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        spacing: Metrics.spacingLg

        GridLayout {
            visible: root.showTabs || root.showSearch || root.showModelFilter
            Layout.fillWidth: true
            columns: width < Metrics.breakpointSm ? 1 : 2
            columnSpacing: Metrics.spacingMd
            rowSpacing: Metrics.spacingMd

            RowLayout {
                visible: root.showTabs
                spacing: Metrics.spacingXs
                Layout.fillWidth: true

                Repeater {
                    model: [
                        { value: "all", label: qsTr("ALL PRESETS") },
                        { value: "builtin", label: qsTr("BUILT-IN") },
                        { value: "mine", label: qsTr("MINE") }
                    ]

                    Button {
                        id: tabButton

                        required property var modelData

                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        Layout.preferredHeight: Platform.mobile ? Metrics.minimumTouchTarget : Metrics.tabHeight
                        text: modelData.label
                        checkable: true
                        checked: root.activeTab === modelData.value
                        Accessible.role: Accessible.Button
                        Accessible.checkable: true
                        Accessible.checked: root.activeTab === modelData.value
                        Accessible.name: modelData.label
                        Keys.onReturnPressed: function(event) {
                            if (!event.isAutoRepeat && tabButton.enabled)
                                tabButton.clicked();
                            event.accepted = tabButton.enabled;
                        }
                        Keys.onEnterPressed: function(event) {
                            if (!event.isAutoRepeat && tabButton.enabled)
                                tabButton.clicked();
                            event.accepted = tabButton.enabled;
                        }
                        onClicked: root.selectTab(modelData.value)

                        background: Rectangle {
                            radius: Metrics.radiusSm
                            color: tabButton.checked ? Colors.secondary : tabButton.hovered ? Colors.mutedSurface : Colors.transparent
                            border.width: tabButton.activeFocus ? Metrics.focusRingWidth : 0
                            border.color: Colors.foreground

                            Rectangle {
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.bottom: parent.bottom
                                height: Metrics.borderWidthStrong
                                color: tabButton.checked ? Colors.accent : Colors.transparent
                            }
                        }

                        contentItem: Text {
                            text: tabButton.text
                            color: tabButton.checked ? Colors.foreground : Colors.mutedForeground
                            font: Theme.fontBody
                            horizontalAlignment: Text.AlignHCenter
                            verticalAlignment: Text.AlignVCenter
                            elide: Text.ElideRight
                            textFormat: Text.PlainText
                        }
                    }
                }
            }

            TextField {
                id: searchField

                visible: root.showSearch
                Layout.fillWidth: true
                Layout.columnSpan: root.showTabs || root.showModelFilter ? 1 : 2
                Layout.preferredHeight: Math.max(Metrics.inputHeight, root.targetHeight)
                text: root.searchText
                placeholderText: qsTr("SEARCH ALL PRESETS...")
                maximumLength: 500
                rightPadding: clearSearchButton.width + 2 * Metrics.spacingXs
                color: Colors.foreground
                placeholderTextColor: Colors.mutedForeground
                font: Theme.fontBody
                Accessible.name: qsTr("SEARCH PRESETS")
                Accessible.description: qsTr("FILTER PRESETS BY NAME, PROMPT, OR NOTE")
                onTextChanged: root.searchText = text
                Keys.onEscapePressed: function(event) {
                    root.clearSearch()
                    event.accepted = true
                }

                background: Rectangle {
                    radius: Metrics.radiusField
                    color: Colors.card
                    border.width: searchField.activeFocus ? Metrics.focusRingWidth : Metrics.borderWidth
                    border.color: searchField.activeFocus ? Colors.foreground : Colors.inputBorder
                }

                Button {
                    id: clearSearchButton

                    anchors.right: parent.right
                    anchors.rightMargin: Metrics.spacingXs
                    anchors.verticalCenter: parent.verticalCenter
                    width: Platform.mobile ? Metrics.minimumTouchTarget : Metrics.inputHeightCompact
                    height: Platform.mobile ? Metrics.minimumTouchTarget : Metrics.inputHeightCompact
                    visible: searchField.text.length > 0
                    text: "×"
                    Accessible.role: Accessible.Button
                    Accessible.name: qsTr("CLEAR SEARCH")
                    Keys.onReturnPressed: function(event) {
                        if (!event.isAutoRepeat && clearSearchButton.enabled)
                            clearSearchButton.clicked();
                        event.accepted = clearSearchButton.enabled;
                    }
                    Keys.onEnterPressed: function(event) {
                        if (!event.isAutoRepeat && clearSearchButton.enabled)
                            clearSearchButton.clicked();
                        event.accepted = clearSearchButton.enabled;
                    }
                    onClicked: root.clearSearch()

                    background: Rectangle {
                        radius: Metrics.radiusSm
                        color: clearSearchButton.down || clearSearchButton.hovered ? Colors.secondary : Colors.transparent
                        border.width: clearSearchButton.activeFocus ? Metrics.focusRingWidth : 0
                        border.color: Colors.foreground
                    }

                    contentItem: Text {
                        text: clearSearchButton.text
                        color: Colors.mutedForeground
                        font: Theme.fontTitle
                        horizontalAlignment: Text.AlignHCenter
                        verticalAlignment: Text.AlignVCenter
                        textFormat: Text.PlainText
                    }
                }
            }

            ComboBox {
                id: modelCombo

                visible: root.showModelFilter
                Layout.fillWidth: true
                Layout.columnSpan: root.showTabs || root.showSearch ? 1 : 2
                Layout.preferredHeight: Math.max(Metrics.inputHeight, root.targetHeight)
                model: root.modelOptions
                displayText: root.modelLabel(root.modelFilter)
                Accessible.role: Accessible.ComboBox
                Accessible.description: qsTr("USE THE UP AND DOWN ARROW KEYS TO CHANGE THE MODEL FILTER")
                Accessible.name: qsTr("FILTER PRESETS BY MODEL")
                onActivated: function(index) {
                    root.selectModel(String(root.modelOptions[index]))
                }
                onModelChanged: currentIndex = Math.max(0, root.modelOptions.indexOf(root.modelFilter))

                delegate: ItemDelegate {
                    required property var modelData
                    required property int index

                    width: modelCombo.width
                    height: Math.max(implicitHeight, root.targetHeight)
                    text: root.modelLabel(String(modelData))
                    highlighted: modelCombo.highlightedIndex === index
                    Accessible.name: text
                    onClicked: root.selectModel(String(modelData))
                }

                contentItem: Text {
                    leftPadding: Metrics.spacingMd
                    rightPadding: modelCombo.indicator.width + Metrics.spacingMd
                    text: modelCombo.displayText
                    color: Colors.foreground
                    font: Theme.fontBody
                    verticalAlignment: Text.AlignVCenter
                    elide: Text.ElideRight
                    textFormat: Text.PlainText
                }

                background: Rectangle {
                    radius: Metrics.radiusField
                    color: Colors.card
                    border.width: modelCombo.activeFocus ? Metrics.focusRingWidth : Metrics.borderWidth
                    border.color: modelCombo.activeFocus ? Colors.foreground : Colors.inputBorder
                }
            }
        }

        GridView {
            id: grid

            Layout.fillWidth: true
            Layout.preferredHeight: root.maximumVisibleRows > 0
                    ? Math.min(root.fullGridHeight, root.boundedGridHeight)
                    : root.fullGridHeight
            visible: count > 0
            model: root.effectiveModel
            cellWidth: root.tileWidth + root.spacing
            cellHeight: root.tileHeight + root.spacing
            leftMargin: 0
            rightMargin: -root.spacing
            topMargin: 0
            bottomMargin: -root.spacing
            interactive: root.fullGridHeight > height + 1
            clip: true
            flickableDirection: Flickable.VerticalFlick
            boundsBehavior: Flickable.StopAtBounds
            reuseItems: true
            cacheBuffer: Math.max(0, Math.round(cellHeight))
            keyNavigationEnabled: false
            ScrollBar.vertical: StyledScrollBar {
                thin: true
            }
            onCountChanged: {
                root.focusRequestSerial += 1
                currentIndex = count > 0 ? Math.max(0, Math.min(currentIndex, count - 1)) : -1
            }
            Component.onCompleted: currentIndex = count > 0 ? 0 : -1
            Accessible.role: Accessible.List
            Accessible.name: qsTr("PRESETS")

            delegate: PresetTile {
                required property int index

                width: root.tileWidth
                height: root.tileHeight
                preset: root.itemAt(index)
                compact: root.compact
                readOnly: root.readOnly || Boolean(preset && (preset.isBuiltIn || preset.builtin))
                selected: root.selectedPresetId.length > 0 && root.entryId(preset) === root.selectedPresetId
                showActions: root.showActions && !root.compact
                activeFocusOnTab: grid.currentIndex === index
                onActiveFocusChanged: {
                    if (activeFocus)
                        grid.currentIndex = index
                }
                onActivated: function(presetValue) {
                    root.activateEntry(presetValue, index)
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
                Keys.onPressed: function(event) {
                    switch (event.key) {
                    case Qt.Key_Left:
                        root.navigateFrom(index, -1)
                        break
                    case Qt.Key_Right:
                        root.navigateFrom(index, 1)
                        break
                    case Qt.Key_Up:
                        root.navigateVertically(index, -root.columnCount)
                        break
                    case Qt.Key_Down:
                        root.navigateVertically(index, root.columnCount)
                        break
                    case Qt.Key_Home:
                        root.focusIndex(0)
                        break
                    case Qt.Key_End:
                        root.focusIndex(grid.count - 1)
                        break
                    default:
                        event.accepted = false
                        return
                    }
                    event.accepted = true
                }
            }
        }

        ColumnLayout {
            visible: root.busy || grid.count === 0
            Layout.fillWidth: true
            Layout.preferredHeight: Metrics.placeholderHeight
            spacing: Metrics.spacingMd

            Item {
                Layout.fillHeight: true
            }

            Text {
                Layout.alignment: Qt.AlignHCenter
                Layout.maximumWidth: Math.max(0, root.width - Metrics.spacing2xl)
                text: root.busy ? qsTr("LOADING PRESETS…") : root.searchText.trim().length > 0 ? qsTr("NO PRESETS MATCH “%1”.").arg(root.searchText.trim()) : qsTr("NO PRESETS YET.")
                color: Colors.mutedForeground
                font: Theme.fontBody
                horizontalAlignment: Text.AlignHCenter
                wrapMode: Text.Wrap
                textFormat: Text.PlainText
            }

            Button {
                id: clearSearchEmptyButton

                Layout.alignment: Qt.AlignHCenter
                Layout.minimumHeight: root.targetHeight
                visible: !root.busy && root.searchText.length > 0
                text: qsTr("CLEAR SEARCH")
                Accessible.role: Accessible.Button
                Accessible.name: qsTr("CLEAR SEARCH")
                Keys.onReturnPressed: function(event) {
                    if (!event.isAutoRepeat && clearSearchEmptyButton.enabled)
                        clearSearchEmptyButton.clicked();
                    event.accepted = clearSearchEmptyButton.enabled;
                }
                Keys.onEnterPressed: function(event) {
                    if (!event.isAutoRepeat && clearSearchEmptyButton.enabled)
                        clearSearchEmptyButton.clicked();
                    event.accepted = clearSearchEmptyButton.enabled;
                }
                onClicked: root.clearSearch()
            }

            Button {
                id: createPresetButton

                Layout.alignment: Qt.AlignHCenter
                Layout.minimumHeight: root.targetHeight
                visible: !root.busy && root.searchText.length === 0 && root.showCreateAction && root.activeTab !== "builtin"
                text: qsTr("CREATE A PRESET")
                Accessible.role: Accessible.Button
                Accessible.name: qsTr("CREATE A PRESET")
                Keys.onReturnPressed: function(event) {
                    if (!event.isAutoRepeat && createPresetButton.enabled)
                        createPresetButton.clicked();
                    event.accepted = createPresetButton.enabled;
                }
                Keys.onEnterPressed: function(event) {
                    if (!event.isAutoRepeat && createPresetButton.enabled)
                        createPresetButton.clicked();
                    event.accepted = createPresetButton.enabled;
                }
                onClicked: root.createRequested()
            }

            Item {
                Layout.fillHeight: true
            }
        }
    }
}
