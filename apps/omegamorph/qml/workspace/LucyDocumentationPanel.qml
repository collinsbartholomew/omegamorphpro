pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Layouts

Item {
    id: root

    objectName: "lucyDocumentationPanel"
    property string modelFamily: "lucy"
    property var registry: content.registry
    property string surface: "api"
    property string currentVersion: ""
    property string generationSurface: "realtime"
    property var generationSurfaceChangeHandler: null
    property string apiSurface: "realtime"
    property alias panelItem: contentLoader.item

    readonly property var versionList: root.registry !== null && root.registry !== undefined
                                       && Array.isArray(root.registry.versions) ? root.registry.versions : []
    readonly property var documentationVersion: resolveVersion()
    readonly property var media: root.registry !== null && root.registry !== undefined
                                 && root.registry.media !== undefined && root.registry.media !== null
                                 ? root.registry.media : ({})

    function changeApiSurface(value) {
        const normalized = String(value) === "batch" ? "batch" : "realtime"
        root.apiSurface = normalized
        root.generationSurface = normalized
        if (root.generationSurfaceChangeHandler !== null && root.generationSurfaceChangeHandler !== undefined)
            root.generationSurfaceChangeHandler(normalized)
    }

    function resolveVersion() {
        const requested = root.currentVersion.length > 0 ? root.currentVersion
                          : root.registry !== null && root.registry !== undefined
                            && root.registry.defaultVersion !== undefined ? String(root.registry.defaultVersion) : ""
        let fallback = null
        for (let index = 0; index < root.versionList.length; ++index) {
            const candidate = root.versionList[index]
            if (String(candidate.surface).toLowerCase() !== root.apiSurface)
                continue
            if (fallback === null)
                fallback = candidate
            if (String(candidate.id) === requested || String(candidate.key) === requested
                    || String(candidate.versionLabel) === requested)
                return candidate
        }
        return fallback
    }

    onGenerationSurfaceChanged: root.apiSurface = root.generationSurface === "batch" ? "batch" : "realtime"

    LucyRegistry {
        id: content
    }

    Loader {
        id: contentLoader

        anchors.fill: parent
        asynchronous: false
        sourceComponent: root.surface === "about" ? aboutView : apiView
    }

    Component {
        id: apiView

        Item {
            property alias apiPanel: apiPanel

            ColumnLayout {
                anchors.fill: parent
                spacing: Metrics.spacingNone

                SegmentedControl {
                    Layout.leftMargin: Metrics.spacingLg
                    Layout.topMargin: Metrics.spacingMd
                    Layout.bottomMargin: Metrics.spacingSm
                    model: [
                        { value: "realtime", label: qsTr("Realtime") },
                        { value: "batch", label: qsTr("Batch") }
                    ]
                    currentValue: root.apiSurface
                    variant: "toggle"
                    accessibleName: qsTr("Lucy API surface")
                    onActivated: function(value) {
                        root.changeApiSurface(String(value))
                    }
                }

                LucyApiPanel {
                    id: apiPanel

                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    modelFamily: root.modelFamily
                    surface: root.apiSurface
                    modelVersion: root.documentationVersion
                    registry: root.versionList
                    realtimeExamples: root.media.realtimeExamples !== undefined ? root.media.realtimeExamples : []
                }
            }
        }
    }

    Component {
        id: aboutView

        LucyAboutPanel {
            modelFamily: root.modelFamily
            family: root.registry
            generationSurface: root.generationSurface
        }
    }
}
