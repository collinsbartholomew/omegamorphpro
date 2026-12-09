pragma ComponentBehavior: Bound
import OmegaMorph
import QtMultimedia
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Item {
    id: root

    objectName: "modelWorkspace"

    property string modelFamily: "lucy"
    property var registry: ({})
    property Component apiAboutComponent: null
    property Component batchComponent: null
    property string batchNavigationRoute: ""
    property string localSurface: "realtime"
    property string localGenerationSurface: "realtime"
    property string localVersion: ""
    readonly property string surface: root.applicationSurface.length > 0
        ? root.applicationSurface : root.localSurface
    readonly property string currentVersion: root.applicationVersion.length > 0
        ? root.applicationVersion : root.localVersion.length > 0
        ? root.localVersion : root.defaultVersionId()
    property alias realtimeItem: realtimeLoader.item
    property alias batchItem: batchLoader.item
    property alias documentationItem: documentationLoader.item
    property alias aboutItem: aboutLoader.item
    property bool realtimeSurfaceRetained: false
    property bool batchSurfaceRetained: false
    property bool documentationSurfaceRetained: false
    property bool aboutSurfaceRetained: false

    readonly property string applicationSurface: App.currentSurface !== undefined ? root.normalizedSurface(App.currentSurface) : ""
    readonly property string applicationVersion: App.currentVersion !== undefined ? String(App.currentVersion) : ""
    readonly property string currentGenerationSurface: root.applicationSurface === "realtime" || root.applicationSurface === "batch"
                                                     ? root.applicationSurface : root.localGenerationSurface
    readonly property string title: root.registryText("title", qsTr("Model"))
    readonly property string description: root.registryText("description", "")
    readonly property var versionOptions: root.versionsForSurface(root.generationSurface())
    readonly property var selectedVersion: root.resolveVersion()
    readonly property string selectedVersionId: root.versionId(root.selectedVersion)
    readonly property bool compact: width < Metrics.mobileBreakpoint
    readonly property int surfaceIndex: {
        if (root.surface === "batch")
            return 1
        if (root.surface === "api")
            return 2
        if (root.surface === "about")
            return 3
        return 0
    }

    signal surfaceChangeRequested(string surfaceName)
    signal versionChangeRequested(string versionId)
    signal batchNavigationRequested(string route)

    function normalizedSurface(value) {
        const name = String(value === undefined || value === null ? "" : value).toLowerCase()
        if (name === "batch")
            return "batch"
        if (name === "api")
            return "api"
        if (name === "about")
            return "about"
        return name.length > 0 ? "realtime" : ""
    }

    function registryValue(name, fallback) {
        if (root.registry === null || root.registry === undefined)
            return fallback
        const value = root.registry[name]
        return value === undefined || value === null ? fallback : value
    }

    function registryText(name, fallback) {
        return String(root.registryValue(name, fallback))
    }

    function generationSurface() {
        return root.currentGenerationSurface
    }

    function versionId(value) {
        if (value === null || value === undefined)
            return ""
        if (typeof value !== "object")
            return String(value)
        const names = ["id", "modelId", "model", "key", "value", "version"]
        for (let index = 0; index < names.length; ++index) {
            const field = value[names[index]]
            if (field !== undefined && field !== null && String(field).length > 0)
                return String(field)
        }
        return ""
    }

    function canonicalVersionId(value) {
        const id = root.versionId(value).trim()
        if (id === "lucy-latest")
            return "lucy-2.6"
        if (id.startsWith("lucy-latest|"))
            return "lucy-2.6|" + id.substring("lucy-latest|".length)
        return id
    }

    function canonicalModelId(value) {
        const id = root.canonicalVersionId(value)
        const separator = id.indexOf("|")
        return separator > 0 ? id.substring(0, separator) : id
    }

    function acceptedAllowlistIsEmpty() {
        if (App.tenantValidated !== true)
            return false
        const allowed = App.allowedModelIds
        return allowed !== undefined && allowed !== null && allowed.length === 0
    }

    function realtimeVersionAllowed(value) {
        const selection = root.canonicalVersionId(value)
        const separator = selection.indexOf("|")
        if (separator > 0 && selection.substring(separator + 1) !== "realtime")
            return false
        const id = root.canonicalModelId(selection)
        if (id.length === 0 || root.acceptedAllowlistIsEmpty())
            return false
        const allowed = App.allowedModelIds
        if (allowed === undefined || allowed === null || allowed.length === 0)
            return true
        for (const configured of allowed) {
            const candidate = root.canonicalVersionId(configured)
            if (candidate === id || candidate === id + "|realtime")
                return true
        }
        return false
    }

    function versionLabel(value) {
        if (value === null || value === undefined)
            return qsTr("Select version")
        if (typeof value !== "object")
            return String(value)
        const names = ["dropdownLabel", "label", "versionLabel", "title", "name", "id", "modelId"]
        for (let index = 0; index < names.length; ++index) {
            const field = value[names[index]]
            if (field !== undefined && field !== null && String(field).length > 0)
                return String(field)
        }
        return qsTr("Model version")
    }

    function versionDescription(value) {
        if (value === null || value === undefined || typeof value !== "object")
            return ""
        const names = ["dropdownDescription", "description", "summary"]
        for (let index = 0; index < names.length; ++index) {
            const field = value[names[index]]
            if (field !== undefined && field !== null)
                return String(field)
        }
        return ""
    }

    function versionSurface(value) {
        if (value === null || value === undefined || typeof value !== "object")
            return "realtime"
        const surfaceValue = value.surface !== undefined ? value.surface : value.mode !== undefined ? value.mode : value.generationKind
        const name = String(surfaceValue === undefined || surfaceValue === null ? "realtime" : surfaceValue).toLowerCase()
        return name === "batch" || name === "queue" ? "batch" : "realtime"
    }

    function allVersions() {
        const versions = root.registryValue("versions", [])
        return versions !== null && versions !== undefined && versions.length !== undefined ? versions : []
    }

    function versionsForSurface(surfaceName) {
        const result = []
        const versions = root.allVersions()
        const filterRealtimeOffers = root.surface === "realtime" && surfaceName === "realtime"
        for (let index = 0; index < versions.length; ++index) {
            if (root.versionSurface(versions[index]) === surfaceName
                    && (!filterRealtimeOffers || root.realtimeVersionAllowed(versions[index])))
                result.push(versions[index])
        }
        return result
    }

    function defaultVersionId() {
        const configured = root.registryValue("defaultVersion", "")
        if (configured !== null && configured !== undefined) {
            if (typeof configured === "object")
                return root.versionId(configured)
            if (String(configured).length > 0)
                return String(configured)
        }
        return root.versionOptions.length > 0 ? root.versionId(root.versionOptions[0]) : ""
    }

    function resolveVersion() {
        const selectedId = root.canonicalVersionId(root.currentVersion)
        for (let index = 0; index < root.versionOptions.length; ++index) {
            const candidate = root.versionOptions[index]
            if (root.versionId(candidate) === selectedId)
                return candidate
            if (candidate !== null && candidate !== undefined && typeof candidate === "object") {
                if (String(candidate.versionLabel !== undefined ? candidate.versionLabel : "") === selectedId
                        || String(candidate.key !== undefined ? candidate.key : "") === selectedId)
                    return candidate
            }
        }
        const configured = root.registryValue("defaultVersion", null)
        if (configured !== null && configured !== undefined && typeof configured === "object"
                && root.versionSurface(configured) === root.generationSurface())
            return configured
        if (root.versionOptions.length > 0) {
            for (let index = 0; index < root.versionOptions.length; ++index) {
                if (root.versionId(root.versionOptions[index]) === root.defaultVersionId())
                    return root.versionOptions[index]
            }
            return root.versionOptions[0]
        }
        return null
    }

    function versionIndex(value) {
        const id = root.canonicalModelId(value)
        for (let index = 0; index < root.versionOptions.length; ++index) {
            if (root.versionId(root.versionOptions[index]) === id)
                return index
        }
        return -1
    }

    function selectSurface(surfaceName) {
        const normalized = root.normalizedSurface(surfaceName)
        if (normalized.length === 0 || normalized === root.surface || Session.active)
            return false
        if (normalized === "realtime" || normalized === "batch")
            root.localGenerationSurface = normalized
        root.localSurface = normalized
        if (typeof App.setCurrentSurface === "function")
            App.setCurrentSurface(normalized)
        root.surfaceChangeRequested(normalized)
        return true
    }

    function selectGenerationSurface(surfaceName) {
        const normalized = root.normalizedSurface(surfaceName)
        if ((normalized !== "realtime" && normalized !== "batch") || normalized === root.currentGenerationSurface)
            return false
        if (root.surface === "realtime" || root.surface === "batch")
            return root.selectSurface(normalized)
        root.localGenerationSurface = normalized
        return true
    }

    function selectVersion(versionIdValue) {
        const id = root.canonicalModelId(versionIdValue)
        if (id.length === 0 || Session.active
                || (root.surface === "realtime" && !root.realtimeVersionAllowed(versionIdValue))
                || root.versionIndex(id) < 0)
            return false
        root.localVersion = id
        if (typeof App.setCurrentVersion === "function")
            App.setCurrentVersion(id)
        if (typeof Session.setModel === "function")
            Session.setModel(id)
        root.versionChangeRequested(id)
        return true
    }

    function openBatchNavigation() {
        root.batchNavigationRequested(root.batchNavigationRoute)
    }

    function configureExternalLoader(loader) {
        const item = loader.item
        if (item === null || item === undefined)
            return
        if ("modelFamily" in item)
            item.modelFamily = root.modelFamily
        if ("registry" in item)
            item.registry = root.registry
        if ("surface" in item)
            item.surface = root.surface
        if ("currentVersion" in item)
            item.currentVersion = root.selectedVersionId
        if ("generationSurface" in item)
            item.generationSurface = root.currentGenerationSurface
        if ("generationSurfaceChangeHandler" in item)
            item.generationSurfaceChangeHandler = root.selectGenerationSurface
        if ("version" in item)
            item.version = root.selectedVersion
        if ("selectedVersion" in item)
            item.selectedVersion = root.selectedVersion
    }

    function aboutClipAt(index) {
        const clips = root.registryValue("aboutClips", [])
        return clips !== null && clips !== undefined && index >= 0 && index < clips.length ? clips[index] : ""
    }

    onApplicationSurfaceChanged: {
        if (root.applicationSurface.length > 0)
            root.localSurface = root.applicationSurface
        if (root.applicationSurface === "realtime" || root.applicationSurface === "batch")
            root.localGenerationSurface = root.applicationSurface
    }
    onCurrentGenerationSurfaceChanged: {
        root.configureExternalLoader(batchLoader)
        root.configureExternalLoader(documentationLoader)
        root.configureExternalLoader(aboutLoader)
    }
    onModelFamilyChanged: {
        root.configureExternalLoader(batchLoader)
        root.configureExternalLoader(documentationLoader)
        root.configureExternalLoader(aboutLoader)
    }
    onRegistryChanged: {
        root.configureExternalLoader(batchLoader)
        root.configureExternalLoader(documentationLoader)
        root.configureExternalLoader(aboutLoader)
    }
    onSurfaceChanged: {
        root.configureExternalLoader(batchLoader)
        root.configureExternalLoader(documentationLoader)
        root.configureExternalLoader(aboutLoader)
    }
    onSelectedVersionIdChanged: {
        root.configureExternalLoader(batchLoader)
        root.configureExternalLoader(documentationLoader)
        root.configureExternalLoader(aboutLoader)
    }

    implicitWidth: Metrics.contentWidthWide
    implicitHeight: Metrics.windowHeight
    clip: true

    Accessible.role: Accessible.Grouping
    Accessible.name: root.title

    ColumnLayout {
        anchors.fill: parent
        spacing: Metrics.spacingNone

        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: headerLayout.implicitHeight + 2 * Metrics.spacingLg
            color: Colors.background
            border.color: Colors.border
            border.width: 0

            GridLayout {
                id: headerLayout

                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.margins: Metrics.spacingLg
                columns: root.compact ? 1 : 2
                columnSpacing: Metrics.spacingLg
                rowSpacing: Metrics.spacingMd

                RowLayout {
                    Layout.fillWidth: true
                    Layout.columnSpan: root.compact ? 1 : 1
                    spacing: Metrics.spacingMd

                    Image {
                        id: familyIcon

                        Layout.preferredWidth: Metrics.iconXl
                        Layout.preferredHeight: Metrics.iconXl
                        Layout.alignment: Qt.AlignTop
                        source: iconHover.hovered ? root.registryText("iconHover", root.registryText("icon", "")) : root.registryText("icon", "")
                        asynchronous: true
                        fillMode: Image.PreserveAspectFit
                        visible: String(source).length > 0
                        Accessible.ignored: true

                        HoverHandler {
                            id: iconHover
                        }
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: Metrics.spacing2xs

                        Text {
                            Layout.fillWidth: true
                            text: root.title
                            color: Colors.foreground
                            font: Theme.fontHeadline
                            elide: Text.ElideRight
                            textFormat: Text.PlainText
                            Accessible.role: Accessible.Heading
                            Accessible.name: root.title
                        }

                        Text {
                            Layout.fillWidth: true
                            visible: root.description.length > 0
                            text: root.description
                            color: Colors.mutedForeground
                            font: Theme.fontBody
                            wrapMode: Text.WordWrap
                            maximumLineCount: root.compact ? 3 : 2
                            elide: Text.ElideRight
                            textFormat: Text.PlainText
                            Accessible.ignored: true
                        }
                    }
                }

                ComboBox {
                    id: versionCombo

                    Layout.fillWidth: root.compact
                    Layout.preferredWidth: root.compact ? -1 : Math.max(Metrics.contentWidthNarrow / 2,
                        versionContent.implicitWidth + versionCombo.leftPadding + versionCombo.rightPadding)
                    Layout.alignment: root.compact ? Qt.AlignLeft : Qt.AlignRight | Qt.AlignVCenter
                    Layout.preferredHeight: Metrics.inputHeight
                    model: root.versionOptions
                    currentIndex: root.versionIndex(root.selectedVersion)
                    displayText: root.versionLabel(root.selectedVersion)
                    enabled: !Session.active && root.versionOptions.length > 0
                    font: Theme.fontBody
                    Accessible.role: Accessible.ComboBox
                    Accessible.name: qsTr("Model version")
                    Accessible.description: Session.active ? qsTr("Stop the session before changing model version") : root.versionDescription(root.selectedVersion)
                    onActivated: function(index) {
                        root.selectVersion(root.versionId(root.versionOptions[index]))
                    }

                    delegate: ItemDelegate {
                        id: versionDelegate

                        required property var modelData
                        required property int index

                        width: versionCombo.width
                        implicitHeight: root.compact ? Metrics.minimumTouchTarget : Metrics.controlHeight
                        text: root.versionLabel(modelData)
                        highlighted: versionCombo.highlightedIndex === index
                        font: Theme.fontBody
                        Accessible.name: text
                        Accessible.description: root.versionDescription(modelData)

                        contentItem: Text {
                            text: versionDelegate.text
                            color: Colors.foreground
                            font: versionDelegate.font
                            verticalAlignment: Text.AlignVCenter
                            elide: Text.ElideRight
                            textFormat: Text.PlainText
                        }
                    }

                    contentItem: Text {
                        id: versionContent

                        leftPadding: Metrics.fieldPaddingHorizontal
                        rightPadding: versionCombo.indicator.width + Metrics.spacingMd
                        text: versionCombo.displayText
                        color: Colors.foreground
                        font: versionCombo.font
                        verticalAlignment: Text.AlignVCenter
                        elide: Text.ElideRight
                    }

                    background: Rectangle {
                        radius: Metrics.radiusField
                        color: Colors.card
                        border.width: versionCombo.activeFocus ? Metrics.focusRingWidth : Metrics.borderWidth
                        border.color: versionCombo.activeFocus ? Colors.ring : Colors.inputBorder
                    }
                }
            }
        }

        SegmentedControl {
            id: surfaceTabs

            Layout.fillWidth: true
            Layout.leftMargin: Metrics.spacingLg
            Layout.rightMargin: Metrics.spacingLg
            model: [
                { value: "realtime", label: qsTr("Realtime") },
                { value: "batch", label: qsTr("Batch") },
                { value: "api", label: qsTr("API") },
                { value: "about", label: qsTr("About") }
            ]
            currentValue: root.surface
            variant: "underline"
            equalWidths: root.compact
            accessibleName: qsTr("Model workspace sections")
            enabled: !Session.active
            Accessible.description: Session.active ? qsTr("Stop the session before switching sections") : ""
            onActivated: function(value) {
                root.selectSurface(String(value))
            }
        }

        Rectangle {
            Layout.fillWidth: true
            Layout.preferredHeight: Metrics.dividerHeight
            color: Colors.border
            Accessible.ignored: true
        }

        StackLayout {
            id: workspaceStack

            Layout.fillWidth: true
            Layout.fillHeight: true
            currentIndex: root.surfaceIndex
            clip: true

            Loader {
                id: realtimeLoader

                Layout.fillWidth: true
                Layout.fillHeight: true
                active: root.surfaceIndex === 0 || root.realtimeSurfaceRetained
                asynchronous: false
                sourceComponent: RealtimeWorkspace {
                    modelFamily: root.modelFamily
                    registry: root.registry
                    currentVersion: root.selectedVersionId
                    version: root.selectedVersion
                }
                onLoaded: root.realtimeSurfaceRetained = true
            }

            Loader {
                id: batchLoader

                Layout.fillWidth: true
                Layout.fillHeight: true
                active: root.surfaceIndex === 1 || root.batchSurfaceRetained
                asynchronous: false
                sourceComponent: root.batchComponent !== null ? root.batchComponent : batchFallback
                onLoaded: {
                    root.batchSurfaceRetained = true
                    root.configureExternalLoader(batchLoader)
                }
            }

            Loader {
                id: documentationLoader

                Layout.fillWidth: true
                Layout.fillHeight: true
                active: root.surfaceIndex === 2 || root.documentationSurfaceRetained
                asynchronous: false
                sourceComponent: root.apiAboutComponent !== null ? root.apiAboutComponent : apiFallback
                onLoaded: {
                    root.documentationSurfaceRetained = true
                    root.configureExternalLoader(documentationLoader)
                }
            }

            Loader {
                id: aboutLoader

                Layout.fillWidth: true
                Layout.fillHeight: true
                active: root.surfaceIndex === 3 || root.aboutSurfaceRetained
                asynchronous: false
                sourceComponent: root.apiAboutComponent !== null ? root.apiAboutComponent : aboutFallback
                onLoaded: {
                    root.aboutSurfaceRetained = true
                    root.configureExternalLoader(aboutLoader)
                }
            }
        }
    }

    Component {
        id: apiFallback

        EmptyState {
            title: qsTr("API documentation is unavailable")
            body: qsTr("No native API documentation is registered for this model version. Realtime controls remain available in the Realtime tab.")
            framed: false
        }
    }

    Component {
        id: batchFallback

        EmptyState {
            title: qsTr("Batch generation is unavailable")
            body: root.selectedVersion !== null && root.selectedVersion !== undefined
                  && root.selectedVersion.generationDisabledReason !== undefined
                  && String(root.selectedVersion.generationDisabledReason).length > 0
                  ? String(root.selectedVersion.generationDisabledReason)
                  : qsTr("The backend does not yet expose a supported batch job contract. No generation request can be submitted.")
            actionText: root.batchNavigationRoute.length > 0 ? qsTr("Open batch editor") : ""
            framed: false
            onAction: root.openBatchNavigation()
        }
    }

    Component {
        id: aboutFallback

        ScrollView {
            id: aboutScroll

            property string selectedClip: root.registryText("heroVideo", "")

            contentWidth: availableWidth
            padding: App.windowWidth < Metrics.mobileBreakpoint ? Metrics.pagePaddingMobile
                    : App.windowWidth >= Metrics.wideBreakpoint ? Metrics.pagePaddingWide : Metrics.pagePadding
            clip: true

            ColumnLayout {
                width: aboutScroll.availableWidth
                spacing: Metrics.spacingXl

                Item {
                    Layout.fillWidth: true
                    Layout.preferredHeight: Math.max(Metrics.contentWidthNarrow * 9 / 16, width * 9 / 16)

                    Image {
                        anchors.fill: parent
                        source: root.registryText("poster", "")
                        asynchronous: true
                        fillMode: Image.PreserveAspectFit
                        visible: aboutPlayer.playbackState !== MediaPlayer.PlayingState
                        Accessible.ignored: true
                    }

                    VideoOutput {
                        id: aboutVideoOutput

                        anchors.fill: parent
                        fillMode: VideoOutput.PreserveAspectFit
                    }

                    MediaPlayer {
                        id: aboutPlayer

                        source: aboutScroll.selectedClip
                        videoOutput: aboutVideoOutput
                        audioOutput: AudioOutput {
                            muted: true
                        }
                    }
                }

                RowLayout {
                    Layout.fillWidth: true
                    visible: aboutScroll.selectedClip.length > 0
                    spacing: Metrics.spacingSm

                    PrimaryButton {
                        Layout.preferredHeight: root.compact ? Metrics.minimumTouchTarget : implicitHeight
                        text: aboutPlayer.playbackState === MediaPlayer.PlayingState ? qsTr("Pause") : qsTr("Play")
                        accessibleDescription: qsTr("Play or pause the selected local model clip")
                        onClicked: {
                            if (aboutPlayer.playbackState === MediaPlayer.PlayingState)
                                aboutPlayer.pause()
                            else
                                aboutPlayer.play()
                        }
                    }

                    Text {
                        Layout.fillWidth: true
                        text: qsTr("Local model preview")
                        color: Colors.mutedForeground
                        font: Theme.fontSmall
                        elide: Text.ElideRight
                    }
                }

                Text {
                    Layout.fillWidth: true
                    text: root.description
                    color: Colors.foreground
                    font: Theme.fontBodyLarge
                    wrapMode: Text.WordWrap
                    textFormat: Text.PlainText
                }

                Text {
                    Layout.fillWidth: true
                    visible: root.registryValue("aboutClips", []).length > 0
                    text: qsTr("Example clips")
                    color: Colors.foreground
                    font: Theme.fontTitle
                    Accessible.role: Accessible.Heading
                    Accessible.name: text
                }

                Flow {
                    Layout.fillWidth: true
                    spacing: Metrics.spacingSm

                    Repeater {
                        model: root.registryValue("aboutClips", [])

                        delegate: SecondaryButton {
                            required property var modelData
                            required property int index

                            height: root.compact ? Metrics.minimumTouchTarget : implicitHeight
                            text: qsTr("Example %1").arg(index + 1)
                            selected: aboutScroll.selectedClip === String(modelData)
                            accessibleDescription: qsTr("Select local example clip %1").arg(index + 1)
                            onClicked: {
                                aboutPlayer.stop()
                                aboutScroll.selectedClip = String(modelData)
                                aboutPlayer.play()
                            }
                        }
                    }
                }

                Item {
                    Layout.preferredHeight: Metrics.spacingXl
                }
            }
        }
    }
}
