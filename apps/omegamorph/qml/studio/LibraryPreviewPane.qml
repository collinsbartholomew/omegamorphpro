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
    property int padding: Metrics.spacingLg

    readonly property bool hasPreset: root.preset !== null && root.preset !== undefined && root.presetId.length > 0
    readonly property string presetId: root.hasPresetValue ? String(root.field(["id", "presetId"], "")) : ""
    readonly property bool hasPresetValue: root.preset !== null && root.preset !== undefined
    readonly property bool builtIn: Boolean(root.field(["isBuiltIn", "builtin"], false))
    readonly property string presetName: String(root.field(["name"], qsTr("UNTITLED PRESET")))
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
            return qsTr("LUCY")
        if (family === "lucy-restyle")
            return qsTr("LUCY RESTYLE")
        if (family === "lucy-vton")
            return qsTr("LUCY TRY-ON")
        return family
    }

    function syncLabel() {
        if (root.builtIn)
            return qsTr("BUILT-IN")
        if (root.syncState === "synced" && root.serverPresent)
            return qsTr("SYNCED CHARACTER")
        if (root.syncState === "cached")
            return qsTr("CACHED CHARACTER")
        if (root.syncState === "local_changes")
            return qsTr("LOCAL CHANGES")
        if (root.syncState === "conflict")
            return qsTr("SYNC CONFLICT")
        if (root.syncState === "missing")
            return qsTr("MISSING ON SERVER")
        return qsTr("LOCAL ONLY")
    }

    implicitWidth: Metrics.drawerWidth
    implicitHeight: content.implicitHeight + root.padding * 2
    color: Colors.card
    border.width: Metrics.borderWidth
    border.color: Colors.border
    radius: Metrics.radiusBase

    Accessible.role: Accessible.Grouping
    Accessible.name: root.hasPreset ? qsTr("PREVIEW AND ACTIONS FOR %1").arg(root.presetName) : qsTr("PRESET PREVIEW")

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
            title: qsTr("SELECT A PRESET")
            body: qsTr("CHOOSE A LIBRARY ITEM TO INSPECT ITS PROMPT, REFERENCE ARTWORK, VERSIONS, AND AVAILABLE ACTIONS.")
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
                text: qsTr("PUBLISHED LOCALLY")
                variant: "secondary"
            }
        }

        BeforeAfterSlider {
            Layout.fillWidth: true
            Layout.preferredHeight: implicitHeight
            visible: root.hasPreset
            beforeSource: ""
            afterSource: root.comparisonSource
            beforeLabel: qsTr("STORED")
            afterLabel: root.referenceOnly ? qsTr("REFERENCE") : qsTr("PRESET PREVIEW")
            comparisonLabel: root.referenceOnly ? qsTr("COMPARE THE STORED PRESET WITH THE REFERENCE IMAGE") : qsTr("COMPARE THE STORED PRESET WITH LOCAL PRESET ARTWORK")
            enabled: root.comparisonSource.length > 0
        }

        Text {
            Layout.fillWidth: true
            visible: root.hasPreset
            text: root.previewSource.length > 0 ? qsTr("THIS COMPARES BUNDLED LOCAL ARTWORK. IT DOES NOT GENERATE A NEW RESULT.") : root.referenceOnly ? qsTr("THE RIGHT SIDE IS A REFERENCE IMAGE, NOT A GENERATED RESULT.") : qsTr("NO LOCAL PREVIEW ARTWORK IS STORED FOR THIS PRESET.")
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
            text: qsTr("PROMPT")
            color: Colors.mutedForeground
            font: Theme.fontCaption
            Accessible.role: Accessible.Heading
            Accessible.name: text
            textFormat: Text.PlainText
        }

        Text {
            Layout.fillWidth: true
            visible: root.hasPreset
            text: root.prompt.length > 0 ? root.prompt : qsTr("REFERENCE-ONLY PRESET")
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
                text: qsTr("VERSION")
                color: Colors.mutedForeground
                font: Theme.fontSmall
                textFormat: Text.PlainText
            }

            Text {
                Layout.fillWidth: true
                text: root.builtIn ? qsTr("READ-ONLY") : qsTr("%1 · %2 SAVED").arg(root.currentVersion).arg(root.versionCount)
                color: Colors.mutedForeground
                font: Theme.fontSmall
                horizontalAlignment: Text.AlignRight
                elide: Text.ElideRight
                textFormat: Text.PlainText
            }

            Text {
                text: qsTr("FOLDER")
                color: Colors.mutedForeground
                font: Theme.fontSmall
                textFormat: Text.PlainText
            }

            Text {
                Layout.fillWidth: true
                text: root.builtIn ? qsTr("BUILT-IN LIBRARY") : root.folderName.length > 0 ? root.folderName : qsTr("GENERAL")
                color: Colors.mutedForeground
                font: Theme.fontSmall
                horizontalAlignment: Text.AlignRight
                elide: Text.ElideRight
                textFormat: Text.PlainText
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
                text: qsTr("OPEN BEFORE/AFTER COMPARISON")
                Accessible.description: qsTr("COMPARE THE STORED PRESET WITH AN OPTIONAL LOCAL IMAGE OR PROMPT")
                onClicked: root.compareRequested(root.presetId)
            }

            PrimaryButton {
                Layout.fillWidth: true
                Layout.columnSpan: 2
                Layout.preferredHeight: Metrics.minimumTouchTarget
                text: qsTr("USE IN PLAYGROUND")
                Accessible.name: qsTr("USE %1 IN ITS MODEL PLAYGROUND").arg(root.presetName)
                onClicked: root.playgroundRequested(root.presetId)
            }

            SecondaryButton {
                Layout.fillWidth: true
                Layout.preferredHeight: Metrics.minimumTouchTarget
                text: root.builtIn ? qsTr("SAVE PROMPT AS NEW") : qsTr("EDIT")
                Accessible.name: root.builtIn ? qsTr("SAVE THE PROMPT FROM %1 AS A NEW LOCAL PRESET").arg(root.presetName) : qsTr("EDIT %1").arg(root.presetName)
                onClicked: root.builtIn ? root.saveCopyRequested(root.presetId) : root.editRequested(root.presetId)
            }

            SecondaryButton {
                Layout.fillWidth: true
                Layout.preferredHeight: Metrics.minimumTouchTarget
                visible: !root.builtIn
                text: qsTr("SAVE VERSION")
                Accessible.description: qsTr("CREATE A VERSION SNAPSHOT ON THIS DEVICE")
                onClicked: root.saveVersionRequested(root.presetId)
            }

            SecondaryButton {
                Layout.fillWidth: true
                Layout.preferredHeight: Metrics.minimumTouchTarget
                visible: !root.builtIn
                text: qsTr("VERSION HISTORY")
                onClicked: root.historyRequested(root.presetId)
            }

            SecondaryButton {
                Layout.fillWidth: true
                Layout.preferredHeight: Metrics.minimumTouchTarget
                visible: !root.builtIn
                text: qsTr("ROLL BACK")
                Accessible.description: qsTr("CHOOSE A LOCAL VERSION TO RESTORE")
                onClicked: root.rollbackRequested(root.presetId)
            }

            SecondaryButton {
                Layout.fillWidth: true
                Layout.columnSpan: 2
                Layout.preferredHeight: Metrics.minimumTouchTarget
                visible: !root.builtIn
                text: root.published ? qsTr("UNPUBLISH LOCALLY") : qsTr("PUBLISH LOCALLY")
                Accessible.description: qsTr("CHANGES ONLY THE LOCAL PUBLISHING MARKER, NEVER SERVER SHARING")
                onClicked: root.publishRequested(root.presetId)
            }

            SecondaryButton {
                Layout.fillWidth: true
                Layout.columnSpan: 2
                Layout.preferredHeight: Metrics.minimumTouchTarget
                visible: !root.builtIn
                enabled: !root.busy
                text: !root.authenticated ? qsTr("SIGN IN TO SYNC CHARACTER") : root.syncState === "local" ? qsTr("CREATE SERVER CHARACTER") : root.localChanges || root.syncState === "conflict" || root.syncState === "missing" ? qsTr("SYNC SERVER CHARACTER") : qsTr("CHECK SERVER CHARACTER")
                Accessible.description: qsTr("USES THE SERVER CHARACTER CREATE OR UPDATE CONTRACT; A REQUEST IS NOT CONFIRMATION OF PERSISTENCE")
                onClicked: root.syncRequested(root.presetId)
            }

            SecondaryButton {
                Layout.fillWidth: true
                Layout.columnSpan: 2
                Layout.preferredHeight: Metrics.minimumTouchTarget
                visible: !root.builtIn
                text: qsTr("DELETE")
                normalBackground: Colors.destructiveMuted
                hoveredBackground: Colors.destructive
                foregroundColor: Colors.destructive
                hoveredForegroundColor: Colors.destructiveForeground
                Accessible.name: qsTr("DELETE %1").arg(root.presetName)
                onClicked: root.deleteRequested(root.presetId)
            }
        }

        Text {
            Layout.fillWidth: true
            visible: root.hasPreset
            text: root.builtIn ? qsTr("BUILT-INS ARE READ-ONLY. SAVE THE PROMPT AS A NEW LOCAL PRESET, THEN CHOOSE ANY NEEDED REFERENCE AGAIN BEFORE EDITING, VERSIONING, PUBLISHING LOCALLY, OR SYNCHRONIZING A CHARACTER.") : qsTr("FOLDERS, VERSIONS, NOTES, THUMBNAILS, AND PUBLISHING MARKERS STAY ON THIS DEVICE. CHARACTER SYNC SUPPORTS ONLY NAME, PROMPT, FAVORITE, AND SUPPORTED REMOTE IMAGE URLS.")
            color: Colors.mutedForeground
            font: Theme.fontSmall
            lineHeight: Theme.leadingNormal
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
        }
    }
}
