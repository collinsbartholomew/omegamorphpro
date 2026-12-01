pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Layouts

Rectangle {
    id: root

    property var preset: null
    property string folderName: ""
    property bool authenticated: false
    property bool busy: false
    property url sampleSource: "qrc:/presets/unfortunate-model.jpg"
    property int padding: Metrics.spacingLg

    readonly property bool hasPreset: root.preset !== null && root.preset !== undefined && root.presetId.length > 0
    readonly property string presetId: root.hasPresetValue ? String(root.field(["id", "presetId"], "")) : ""
    readonly property bool hasPresetValue: root.preset !== null && root.preset !== undefined
    readonly property bool builtIn: Boolean(root.field(["isBuiltIn", "builtin"], false))
    readonly property string presetName: String(root.field(["name"], qsTr("Untitled preset")))
    readonly property string family: String(root.field(["modelFamily", "model", "family"], "lucy"))
    readonly property string prompt: String(root.field(["prompt", "shortPrompt", "description"], ""))
    readonly property string previewSource: String(root.field(["generatedThumbnailUrl"], root.field(["thumbnailUrl"], "")))
    readonly property string referenceSource: String(root.field(["imageUrl", "referenceImage"], ""))
    readonly property string comparisonSource: root.previewSource.length > 0 ? root.previewSource : root.referenceSource
    readonly property bool referenceOnly: root.previewSource.length === 0 && root.referenceSource.length > 0
    readonly property string syncState: String(root.field(["syncState"], root.builtIn ? "builtin" : "local"))
    readonly property bool serverPresent: Boolean(root.field(["serverPresent"], false))
    readonly property bool localChanges: Boolean(root.field(["localChanges"], false))
    readonly property bool published: Boolean(root.field(["published"], false))
    readonly property int currentVersion: Number(root.field(["currentVersion"], 1))
    readonly property int versionCount: Number(root.field(["versionCount"], 0))

    signal editRequested(string presetId)
    signal saveCopyRequested(string presetId)
    signal saveVersionRequested(string presetId)
    signal historyRequested(string presetId)
    signal rollbackRequested(string presetId)
    signal publishRequested(string presetId)
    signal syncRequested(string presetId)
    signal deleteRequested(string presetId)
    signal playgroundRequested(string presetId)
    signal compareRequested(string presetId)

    function field(names, fallback) {
        if (root.preset === null || root.preset === undefined)
            return fallback
        for (var index = 0; index < names.length; ++index) {
            var value = root.preset[names[index]]
            if (value !== undefined && value !== null)
                return value
        }
        return fallback
    }

    function familyLabel(family) {
        if (family === "lucy")
            return qsTr("Lucy")
        if (family === "lucy-restyle")
            return qsTr("Lucy Restyle")
        if (family === "lucy-vton")
            return qsTr("Lucy Try-On")
        return family
    }

    function syncLabel() {
        if (root.builtIn)
            return qsTr("Built-in")
        if (root.syncState === "synced" && root.serverPresent)
            return qsTr("Synced character")
        if (root.syncState === "cached")
            return qsTr("Cached character")
        if (root.syncState === "local_changes")
            return qsTr("Local changes")
        if (root.syncState === "conflict")
            return qsTr("Sync conflict")
        if (root.syncState === "missing")
            return qsTr("Missing on server")
        return qsTr("Local only")
    }

    implicitWidth: Metrics.drawerWidth
    implicitHeight: content.implicitHeight + root.padding * 2
    color: Colors.card
    border.width: Metrics.borderWidth
    border.color: Colors.border
    radius: Metrics.radiusBase

    Accessible.role: Accessible.Grouping
    Accessible.name: root.hasPreset ? qsTr("Preview and actions for %1").arg(root.presetName) : qsTr("Preset preview")

    ColumnLayout {
        id: content

        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.margins: root.padding
        spacing: Metrics.spacingMd

        LibraryStateView {
            Layout.fillWidth: true
            visible: !root.hasPreset
            framed: false
            padding: Metrics.spacingLg
            title: qsTr("Select a preset")
            body: qsTr("Choose a library item to inspect its prompt, reference artwork, versions, and available actions.")
        }

        RowLayout {
            Layout.fillWidth: true
            visible: root.hasPreset
            spacing: Metrics.spacingSm

            Text {
                Layout.fillWidth: true
                text: root.presetName
                color: Colors.textCloud
                font: Theme.fontHeading
                wrapMode: Text.WordWrap
                maximumLineCount: 2
                elide: Text.ElideRight
                textFormat: Text.PlainText
                Accessible.ignored: true
            }

            Badge {
                text: root.familyLabel(root.family)
                variant: "secondary"
                maxWidth: Metrics.drawerWidth / 2
            }
        }

        Row {
            Layout.fillWidth: true
            visible: root.hasPreset
            spacing: Metrics.spacingSm

            Badge {
                text: root.syncLabel()
                variant: root.syncState === "conflict" || root.syncState === "missing" ? "destructive" : "outline"
                maxWidth: parent.width
            }

            Badge {
                visible: root.published && !root.builtIn
                text: qsTr("Published locally")
                variant: "secondary"
            }
        }

        BeforeAfterSlider {
            Layout.fillWidth: true
            Layout.preferredHeight: implicitHeight
            visible: root.hasPreset
            beforeSource: root.sampleSource
            afterSource: root.comparisonSource
            beforeLabel: qsTr("Sample")
            afterLabel: root.referenceOnly ? qsTr("Reference") : qsTr("Preset preview")
            comparisonLabel: root.referenceOnly ? qsTr("Compare the local sample with the preset reference") : qsTr("Compare the local sample with local preset artwork")
            enabled: root.comparisonSource.length > 0
        }

        Text {
            Layout.fillWidth: true
            visible: root.hasPreset
            text: root.previewSource.length > 0 ? qsTr("This compares bundled local artwork. It does not generate a new result.") : root.referenceOnly ? qsTr("The right side is a reference image, not a generated result.") : qsTr("No local preview artwork is stored for this preset.")
            color: Colors.mutedForeground
            font: Theme.fontSmall
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
        }

        Rectangle {
            Layout.fillWidth: true
            visible: root.hasPreset
            Layout.preferredHeight: Metrics.dividerHeight
            color: Colors.divider
        }

        Text {
            Layout.fillWidth: true
            visible: root.hasPreset
            text: qsTr("Prompt")
            color: Colors.mutedForeground
            font: Theme.fontCaption
            Accessible.role: Accessible.Heading
            Accessible.name: text
        }

        Text {
            Layout.fillWidth: true
            visible: root.hasPreset
            text: root.prompt.length > 0 ? root.prompt : qsTr("Reference-only preset")
            color: root.prompt.length > 0 ? Colors.foreground : Colors.mutedForeground
            font: Theme.fontBody
            lineHeight: Theme.leadingNormal
            wrapMode: Text.WordWrap
            maximumLineCount: 6
            elide: Text.ElideRight
            textFormat: Text.PlainText
        }

        GridLayout {
            Layout.fillWidth: true
            visible: root.hasPreset
            columns: 2
            columnSpacing: Metrics.spacingMd
            rowSpacing: Metrics.spacingXs

            Text {
                text: qsTr("Version")
                color: Colors.mutedForeground
                font: Theme.fontSmall
            }

            Text {
                Layout.fillWidth: true
                text: root.builtIn ? qsTr("Read-only") : qsTr("%1 · %2 saved").arg(root.currentVersion).arg(root.versionCount)
                color: Colors.textSecondary
                font: Theme.fontSmall
                horizontalAlignment: Text.AlignRight
                elide: Text.ElideRight
            }

            Text {
                text: qsTr("Folder")
                color: Colors.mutedForeground
                font: Theme.fontSmall
            }

            Text {
                Layout.fillWidth: true
                text: root.builtIn ? qsTr("Built-in library") : root.folderName.length > 0 ? root.folderName : qsTr("General")
                color: Colors.textSecondary
                font: Theme.fontSmall
                horizontalAlignment: Text.AlignRight
                elide: Text.ElideRight
            }
        }

        GridLayout {
            Layout.fillWidth: true
            visible: root.hasPreset
            columns: 2
            columnSpacing: Metrics.spacingSm
            rowSpacing: Metrics.spacingSm

            SecondaryButton {
                Layout.fillWidth: true
                Layout.columnSpan: 2
                Layout.preferredHeight: Metrics.minimumTouchTarget
                text: qsTr("Open before/after comparison")
                Accessible.description: qsTr("Compare the stored preset with an optional local image or prompt")
                onClicked: root.compareRequested(root.presetId)
            }

            PrimaryButton {
                Layout.fillWidth: true
                Layout.columnSpan: 2
                Layout.preferredHeight: Metrics.minimumTouchTarget
                text: qsTr("Use in playground")
                Accessible.name: qsTr("Use %1 in its model playground").arg(root.presetName)
                onClicked: root.playgroundRequested(root.presetId)
            }

            SecondaryButton {
                Layout.fillWidth: true
                Layout.preferredHeight: Metrics.minimumTouchTarget
                text: root.builtIn ? qsTr("Save prompt as new") : qsTr("Edit")
                Accessible.name: root.builtIn ? qsTr("Save the prompt from %1 as a new local preset").arg(root.presetName) : qsTr("Edit %1").arg(root.presetName)
                onClicked: root.builtIn ? root.saveCopyRequested(root.presetId) : root.editRequested(root.presetId)
            }

            SecondaryButton {
                Layout.fillWidth: true
                Layout.preferredHeight: Metrics.minimumTouchTarget
                visible: !root.builtIn
                text: qsTr("Save version")
                Accessible.description: qsTr("Create a version snapshot on this device")
                onClicked: root.saveVersionRequested(root.presetId)
            }

            SecondaryButton {
                Layout.fillWidth: true
                Layout.preferredHeight: Metrics.minimumTouchTarget
                visible: !root.builtIn
                text: qsTr("Version history")
                onClicked: root.historyRequested(root.presetId)
            }

            SecondaryButton {
                Layout.fillWidth: true
                Layout.preferredHeight: Metrics.minimumTouchTarget
                visible: !root.builtIn
                text: qsTr("Roll back")
                Accessible.description: qsTr("Choose a local version to restore")
                onClicked: root.rollbackRequested(root.presetId)
            }

            SecondaryButton {
                Layout.fillWidth: true
                Layout.columnSpan: 2
                Layout.preferredHeight: Metrics.minimumTouchTarget
                visible: !root.builtIn
                text: root.published ? qsTr("Unpublish locally") : qsTr("Publish locally")
                Accessible.description: qsTr("Changes only the local publishing marker, never server sharing")
                onClicked: root.publishRequested(root.presetId)
            }

            SecondaryButton {
                Layout.fillWidth: true
                Layout.columnSpan: 2
                Layout.preferredHeight: Metrics.minimumTouchTarget
                visible: !root.builtIn
                enabled: !root.busy
                text: !root.authenticated ? qsTr("Sign in to sync character") : root.syncState === "local" ? qsTr("Create server character") : root.localChanges || root.syncState === "conflict" || root.syncState === "missing" ? qsTr("Sync server character") : qsTr("Check server character")
                Accessible.description: qsTr("Uses the server character create or update contract; a request is not confirmation of persistence")
                onClicked: root.syncRequested(root.presetId)
            }

            SecondaryButton {
                Layout.fillWidth: true
                Layout.columnSpan: 2
                Layout.preferredHeight: Metrics.minimumTouchTarget
                visible: !root.builtIn
                text: qsTr("Delete")
                normalBackground: Colors.destructiveMuted
                hoveredBackground: Colors.destructive
                foregroundColor: Colors.destructive
                hoveredForegroundColor: Colors.destructiveForeground
                Accessible.name: qsTr("Delete %1").arg(root.presetName)
                onClicked: root.deleteRequested(root.presetId)
            }
        }

        Text {
            Layout.fillWidth: true
            visible: root.hasPreset
            text: root.builtIn ? qsTr("Built-ins are read-only. Save the prompt as a new local preset, then choose any needed reference again before editing, versioning, publishing locally, or synchronizing a character.") : qsTr("Folders, versions, notes, thumbnails, and publishing markers stay on this device. Character sync supports only name, prompt, favorite, and supported remote image URLs.")
            color: Colors.mutedForeground
            font: Theme.fontSmall
            lineHeight: Theme.leadingNormal
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
        }
    }
}
