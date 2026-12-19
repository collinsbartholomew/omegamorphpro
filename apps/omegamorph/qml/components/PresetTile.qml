import OmegaMorph
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Button {
    id: root

    property var preset: null
    property string presetId: ""
    property string presetName: ""
    property string prompt: ""
    property string imageSource: ""
    property string referenceImageSource: ""
    property string modelFamily: ""
    property string visibility: ""
    property string subtitle: ""
    property bool selected: false
    property bool compact: false
    property bool readOnly: false
    property bool showActions: true
    property bool canEdit: true
    property bool canDelete: true
    property bool canTest: true

    readonly property string effectiveId: root.presetId.length > 0 ? root.presetId : String(root.field(["presetId", "id"], ""))
    readonly property string effectiveName: root.presetName.length > 0 ? root.presetName : String(root.field(["name", "label"], qsTr("UNTITLED PRESET")))
    readonly property string effectivePrompt: root.prompt.length > 0 ? root.prompt : String(root.field(["prompt", "shortPrompt", "description"], ""))
    readonly property string effectiveDescription: String(root.field(["description", "shortPrompt"], ""))
    readonly property string effectiveGeneratedImage: String(root.field(["generatedThumbnailUrl"], ""))
    readonly property string effectiveReferenceImage: root.referenceImageSource.length > 0 ? root.referenceImageSource : String(root.field(["imageUrl", "referenceImage", "image"], ""))
    readonly property string effectiveThumbnailImage: String(root.field(["thumbnailUrl", "thumbnail", "icon"], ""))
    readonly property string effectiveImage: root.imageSource.length > 0 ? root.imageSource : root.effectiveGeneratedImage.length > 0 ? root.effectiveGeneratedImage : root.effectiveReferenceImage.length > 0 ? root.effectiveReferenceImage : root.effectiveThumbnailImage.length > 0 ? root.effectiveThumbnailImage : String(root.field(["displayImage"], ""))
    readonly property string effectiveModel: root.modelFamily.length > 0 ? root.modelFamily : String(root.field(["modelFamily", "model", "family"], ""))
    readonly property string effectiveVisibility: root.visibility.length > 0 ? root.visibility : String(root.field(["visibility"], "private"))
    readonly property bool builtIn: Boolean(root.field(["isBuiltIn", "builtin"], String(root.field(["source"], "")) === "builtin"))
    readonly property string modelLabel: root.labelForModel(root.effectiveModel)
    readonly property string effectiveSubtitle: root.subtitle.length > 0 ? root.subtitle : root.builtIn && root.effectiveDescription.length > 0 ? root.modelLabel + " · " + root.effectiveDescription : root.modelLabel

    signal activated(var presetValue)
    signal openRequested(string presetId)
    signal editRequested(string presetId)
    signal testRequested(string presetId)
    signal deleteRequested(string presetId)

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

    function labelForModel(family) {
        if (family === "lucy")
            return qsTr("LUCY")
        if (family === "lucy-restyle")
            return qsTr("LUCY RESTYLE")
        if (family === "lucy-vton")
            return qsTr("LUCY TRY-ON")
        if (family === "general" || family.length === 0)
            return qsTr("ANY MODEL")
        return family
    }

    implicitWidth: compact ? 112 : 280
    implicitHeight: Math.ceil((width - leftPadding - rightPadding) * (compact ? 1 : 9 / 16)) + topPadding + bottomPadding + 12 + (compact ? 30 : 48)
    padding: Metrics.spacingSm
    bottomPadding: Metrics.spacingMd
    spacing: Metrics.spacingMd
    hoverEnabled: true
    activeFocusOnTab: true
    Accessible.role: Accessible.Button
    Accessible.name: root.builtIn ? qsTr("PREVIEW %1").arg(root.effectiveName) : qsTr("OPEN %1").arg(root.effectiveName)
    Accessible.description: root.effectivePrompt.length > 0 ? root.effectivePrompt : qsTr("%1, %2").arg(root.modelLabel).arg(root.effectiveVisibility === "org" ? qsTr("SHARED") : qsTr("PRIVATE"))
    Accessible.selectable: true
    Accessible.selected: root.selected
    onClicked: {
        root.activated(root.preset)
        root.openRequested(root.effectiveId)
    }

    background: Rectangle {
        radius: Metrics.radiusField
        color: root.down ? Colors.secondary : Colors.card
        border.width: root.selected || root.activeFocus ? Metrics.focusRingWidth : Metrics.borderWidth
        border.color: root.activeFocus ? Colors.foreground : root.selected || root.hovered ? Colors.accent : Colors.border
    }

    contentItem: ColumnLayout {
        spacing: root.spacing

        Item {
            id: cover

            Layout.fillWidth: true
            Layout.preferredHeight: Math.max(Metrics.controlHeightLg, width * (root.compact ? 1 : 9 / 16))
            clip: true

            Rectangle {
                anchors.fill: parent
                radius: Metrics.radiusSm
                color: Colors.mutedSurface
                border.width: Metrics.borderWidth
                border.color: Colors.hairline
            }

            Image {
                id: coverImage

                anchors.fill: parent
                visible: root.effectiveImage.length > 0 && status !== Image.Error
                source: root.effectiveImage
                sourceSize.width: root.compact ? 256 : 512
                sourceSize.height: root.compact ? 256 : 288
                asynchronous: true
                fillMode: Image.PreserveAspectFit
                Accessible.ignored: true
            }

            ColumnLayout {
                anchors.fill: parent
                anchors.margins: root.compact ? Metrics.spacingSm : Metrics.spacingLg
                visible: root.effectiveImage.length === 0 || coverImage.status === Image.Error
                spacing: root.compact ? Metrics.spacingXs : Metrics.spacingSm

                Text {
                    text: "“"
                    color: Colors.mutedForeground
                    font: Qt.font({ family: Theme.fontFamilyBody, pixelSize: root.compact ? Theme.fontSizeSmall : Theme.fontSizeBodyLarge, weight: Theme.fontWeightRegular })
                    opacity: Theme.inactiveOpacity
                    Accessible.ignored: true
                    textFormat: Text.PlainText
                }

                Text {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    text: root.effectivePrompt.length > 0 ? root.compact ? root.effectivePrompt : "“" + root.effectivePrompt + "”" : qsTr("PRESET")
                    color: Colors.mutedForeground
                    font: Qt.font({ family: Theme.fontFamilyBody, pixelSize: root.compact ? Theme.fontSizeMicro : Theme.fontSizeBody, weight: Theme.fontWeightRegular, italic: root.effectivePrompt.length > 0 })
                    wrapMode: Text.Wrap
                    maximumLineCount: 3
                    elide: Text.ElideRight
                    textFormat: Text.PlainText
                    verticalAlignment: Text.AlignTop
                    clip: true
                    Accessible.ignored: true
                }

                Text {
                    Layout.fillWidth: true
                    visible: !root.compact
                    text: qsTr("PROMPT PRESET")
                    color: Colors.mutedForeground
                    font: Qt.font({ family: Theme.fontFamilyBody, pixelSize: Theme.fontSizeSmall, weight: Theme.fontWeightMedium, letterSpacing: Theme.trackingWider, capitalization: Font.AllUppercase })
                    elide: Text.ElideRight
                    opacity: Theme.inactiveOpacity
                    Accessible.ignored: true
                    textFormat: Text.PlainText
                }
            }

            Rectangle {
                anchors.left: parent.left
                anchors.bottom: parent.bottom
                anchors.margins: Metrics.spacingSm
                width: Math.max(0, Math.min(parent.width - 2 * Metrics.spacingSm, promptCoverLabel.implicitWidth + 2 * Metrics.spacingSm))
                height: Metrics.badgeHeight
                radius: Metrics.radiusFull
                visible: root.effectiveImage.length > 0 && root.effectiveGeneratedImage.length === 0 && root.effectiveReferenceImage.length === 0 && coverImage.status !== Image.Error
                color: Colors.secondary

                Text {
                    id: promptCoverLabel

                    anchors.centerIn: parent
                    width: Math.max(0, parent.width - 2 * Metrics.spacingSm)
                    text: qsTr("PROMPT PRESET")
                    color: Colors.mutedForeground
                    font: Theme.fontSmall
                    horizontalAlignment: Text.AlignHCenter
                    elide: Text.ElideRight
                    Accessible.ignored: true
                    textFormat: Text.PlainText
                }
            }

            Rectangle {
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                anchors.margins: Metrics.spacingSm
                width: Math.max(Metrics.minimumTargetSize, Math.round(parent.height / 3))
                height: width
                radius: Metrics.radiusMd
                visible: root.effectiveGeneratedImage.length > 0 && root.effectiveImage === root.effectiveGeneratedImage && root.effectiveReferenceImage.length > 0 && coverImage.status !== Image.Error
                color: Colors.mutedSurface
                border.width: Metrics.borderWidth
                border.color: Colors.border
                clip: true

                Image {
                    anchors.fill: parent
                    anchors.margins: Metrics.borderWidthStrong
                    source: root.effectiveReferenceImage
                    sourceSize.width: Metrics.presetThumbnailSize
                    sourceSize.height: Metrics.presetThumbnailSize
                    asynchronous: true
                    fillMode: Image.PreserveAspectCrop
                    Accessible.ignored: true
                }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            Layout.leftMargin: Metrics.spacingSm
            spacing: Metrics.spacingSm

            ColumnLayout {
                Layout.fillWidth: true
                spacing: Metrics.spacingXs

                Text {
                    Layout.fillWidth: true
                    text: root.effectiveName
                    color: Colors.foreground
                    font: Qt.font({ family: Theme.fontFamilyBody, pixelSize: root.compact ? Theme.fontSizeSmall : Theme.fontSizeBodyLarge, weight: Theme.fontWeightMedium })
                    horizontalAlignment: root.compact ? Text.AlignHCenter : Text.AlignLeft
                    elide: Text.ElideRight
                    textFormat: Text.PlainText
                    Accessible.ignored: true
                }

                Text {
                    Layout.fillWidth: true
                    visible: !root.compact
                    text: root.effectiveSubtitle
                    color: Colors.mutedForeground
                    font: Theme.fontBody
                    elide: Text.ElideRight
                    textFormat: Text.PlainText
                    Accessible.ignored: true
                }
            }

            Rectangle {
                visible: !root.compact && !root.builtIn
                Layout.preferredWidth: Math.min(visibilityLabel.implicitWidth + 2 * Metrics.spacingSm, Math.max(0, root.width * 0.35))
                Layout.maximumWidth: Math.max(0, root.width * 0.35)
                Layout.preferredHeight: Metrics.controlHeightXs
                radius: Metrics.radiusFull
                color: Colors.secondary

                Text {
                    id: visibilityLabel

                    anchors.centerIn: parent
                    width: Math.max(0, parent.width - 2 * Metrics.spacingSm)
                    text: root.effectiveVisibility === "org" ? qsTr("SHARED") : qsTr("PRIVATE")
                    color: Colors.mutedForeground
                    font: Theme.fontSmall
                    horizontalAlignment: Text.AlignHCenter
                    elide: Text.ElideRight
                    Accessible.ignored: true
                    textFormat: Text.PlainText
                }
            }

            Button {
                id: actionsButton

                visible: root.showActions && !root.compact && !root.builtIn && ((root.canEdit && !root.readOnly) || root.canTest || (root.canDelete && !root.readOnly))
                Layout.preferredWidth: Platform.mobile ? Metrics.minimumTouchTarget : Metrics.rowHeightCompact
                Layout.preferredHeight: Platform.mobile ? Metrics.minimumTouchTarget : Metrics.rowHeightCompact
                text: "⋮"
                font: Theme.fontTitle
                Accessible.role: Accessible.Button
                Accessible.name: qsTr("ACTIONS FOR %1").arg(root.effectiveName)
                Accessible.expandable: true
                Accessible.expanded: actionsMenu.opened
                Keys.onReturnPressed: function(event) {
                    if (!event.isAutoRepeat && actionsButton.enabled)
                        actionsButton.clicked();
                    event.accepted = actionsButton.enabled;
                }
                Keys.onEnterPressed: function(event) {
                    if (!event.isAutoRepeat && actionsButton.enabled)
                        actionsButton.clicked();
                    event.accepted = actionsButton.enabled;
                }
                onClicked: actionsMenu.open()

                background: Rectangle {
                    radius: Metrics.radiusSm
                    color: actionsButton.down || actionsButton.hovered ? Colors.secondary : Colors.transparent
                    border.width: actionsButton.activeFocus ? Metrics.focusRingWidth : 0
                    border.color: Colors.foreground
                }

            contentItem: Text {
                text: actionsButton.text
                color: Colors.mutedForeground
                font: actionsButton.font
                horizontalAlignment: Text.AlignHCenter
                verticalAlignment: Text.AlignVCenter
                Accessible.ignored: true
                textFormat: Text.PlainText
            }

                Menu {
                    id: actionsMenu

                    MenuItem {
                        visible: root.canEdit && !root.readOnly && !root.builtIn
                        height: Math.max(implicitHeight, Platform.mobile ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin)
                        text: qsTr("EDIT")
                        Accessible.role: Accessible.MenuItem
                        Accessible.name: text
                        onTriggered: root.editRequested(root.effectiveId)
                    }

                    MenuItem {
                        visible: root.canTest
                        height: Math.max(implicitHeight, Platform.mobile ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin)
                        text: qsTr("TEST IN PLAYGROUND")
                        Accessible.role: Accessible.MenuItem
                        Accessible.name: text
                        onTriggered: root.testRequested(root.effectiveId)
                    }

                    MenuSeparator {
                        visible: root.canDelete && !root.readOnly && !root.builtIn
                    }

                    MenuItem {
                        visible: root.canDelete && !root.readOnly && !root.builtIn
                        height: Math.max(implicitHeight, Platform.mobile ? Metrics.minimumTouchTarget : Metrics.desktopTargetMin)
                        text: qsTr("DELETE")
                        Accessible.role: Accessible.MenuItem
                        Accessible.name: text
                        onTriggered: root.deleteRequested(root.effectiveId)
                    }
                }
            }
        }
    }
}
