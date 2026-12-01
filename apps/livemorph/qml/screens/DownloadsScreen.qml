import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Window
import LiveMorph

Item {
    id: root
    anchors.fill: parent

    property bool _fetched: false
    property var previousFocus: null

    // Downloads-list URLs may only be opened over https from a real host —
    // the C++ layer already blanks disallowed URLs; this is the UI-side check
    // (openExternal would otherwise also accept http/mailto).
    function isAllowedDownloadUrl(url) {
        var m = String(url || "").match(/^https:\/\/([^/?#\s@]+)/i)
        return !!m && m[1].indexOf("@") < 0
    }

    onVisibleChanged: {
        if (visible) {
            _fetched = true
            previousFocus = Window.window ? Window.window.activeFocusItem : null
            Backend.fetchDownloads()
            Qt.callLater(closeButton.forceActiveFocus)
        } else if (previousFocus) {
            var target = previousFocus
            previousFocus = null
            if (target)
                Qt.callLater(target.forceActiveFocus)
        }
    }

    Accessible.role: Accessible.Dialog
    Accessible.name: qsTr("Downloads")
    Keys.onTabPressed: closeButton.forceActiveFocus()
    Keys.onBacktabPressed: closeButton.forceActiveFocus()

    Rectangle {
        anchors.fill: parent
        color: Colors.overlayScrim
        MouseArea { anchors.fill: parent; onClicked: App.closeDownloads() }
    }

    Rectangle {
        anchors.centerIn: parent
        width: Math.min(parent.width - 48, 680)
        height: Math.min(parent.height - 64, 560)
        radius: Theme.radiusLg
        color: Colors.surfaceOverlay
        border.color: Colors.surfaceBorderStrong
        border.width: 1
        clip: true
        MouseArea { anchors.fill: parent }

        CornerTicks {
            anchors.fill: parent
            inset: 10
            tickSize: 10
            thickness: 1
            color: Colors.accent40
            z: Theme.zLocal2
        }

        ColumnLayout {
            anchors.fill: parent
            spacing: 0

            Item {
                Layout.fillWidth: true
                Layout.preferredHeight: 104
                clip: true

                Honeycomb {
                    anchors.fill: parent
                    cellSize: Theme.honeycombCellLg
                    lineColor: Colors.honeycombLineFaint
                    focusX: width * 0.85
                    focusY: height * 0.5
                    fadeRadius: width * 0.55
                    depthEvery: 7
                    circuitEvery: 11
                }

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 28
                    anchors.rightMargin: 20
                    spacing: Theme.spacingLg

                    HexBadge {
                        size: 46
                        iconName: "download"
                        iconSize: 20
                        lineWidth: 1.5
                        lineColor: Colors.accent40
                        fillColor: Colors.accent10
                        iconColor: Colors.accent
                        Layout.alignment: Qt.AlignVCenter
                    }

                    Column {
                        Layout.fillWidth: true
                        spacing: 4
                        Text {
                            text: qsTr("RESOURCE LIBRARY")
                            color: Colors.textMuted
                            font.family: Theme.fontLabel.family
                            font.pixelSize: Theme.fontLabel.pixelSize
                            font.weight: Font.Bold
                            font.letterSpacing: 1.2
                        }
                        Text {
                            width: parent.width
                            text: qsTr("Downloads")
                            color: Colors.textPrimary
                            font.family: Theme.fontHeadline.family
                            font.pixelSize: Theme.fontHeadline.pixelSize
                            font.weight: Font.Bold
                            wrapMode: Text.WordWrap
                        }
                        Text {
                            width: parent.width
                            text: qsTr("Guides, exports, and files from your workspace.")
                            color: Colors.textSecondary
                            font.family: Theme.fontUi.family
                            font.pixelSize: Theme.fontUi.pixelSize
                            wrapMode: Text.WordWrap
                        }
                    }

                    IconButton {
                        id: closeButton
                        name: "x"
                        accessibleName: qsTr("Close downloads")
                        Layout.alignment: Qt.AlignTop
                        Layout.topMargin: 16
                        onClicked: App.closeDownloads()
                    }
                }
            }

            Rectangle {
                Layout.fillWidth: true
                height: 1
                color: Colors.surfaceBorder
            }

            ListView {
                id: listView
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.leftMargin: 20
                Layout.rightMargin: 20
                Layout.topMargin: 16
                Layout.bottomMargin: 16
                visible: !Backend.downloadsLoading && Backend.downloadsModel && Backend.downloadsModel.length > 0
                clip: true
                spacing: Theme.spacingSm
                ScrollBar.vertical: StyledScrollBar { thin: true }
                model: Backend.downloadsModel || []

                delegate: Rectangle {
                    required property var modelData
                    width: ListView.view.width
                    height: 64
                    radius: Theme.radiusMd
                    color: downloadMouseArea.containsMouse ? Colors.surfaceHover : Colors.surfaceRaised
                    border.color: downloadMouseArea.containsMouse ? Colors.surfaceBorderStrong : Colors.surfaceBorderSubtle
                    border.width: 1

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: 14
                        anchors.rightMargin: 12
                        spacing: Theme.spacingMd

                        HexBadge {
                            size: 34
                            iconName: "file-text"
                            iconSize: 16
                            lineColor: Colors.surfaceBorder
                            fillColor: Colors.surfaceBase
                            iconColor: Colors.textSecondary
                            Layout.alignment: Qt.AlignVCenter
                        }

                        Column {
                            Layout.fillWidth: true
                            spacing: 3
                            Text {
                                width: parent.width
                                text: modelData.name || modelData.filename || qsTr("File")
                                color: Colors.textPrimary
                                font.family: Theme.fontUi.family
                                font.pixelSize: Theme.fontUi.pixelSize
                                font.weight: Font.Bold
                                elide: Text.ElideMiddle
                            }
                            Text {
                                                                width: parent.width
                                text: modelData.size || qsTr("External resource")
                                color: Colors.textMuted
                                font.family: Theme.fontMono.family
                                font.pixelSize: Theme.fontMonoTiny.pixelSize
                                elide: Text.ElideRight
                            }
                        }

                        SecondaryButton {
                            compact: true
                            iconName: "download"
                            text: qsTr("DOWNLOAD")
                            Layout.alignment: Qt.AlignVCenter
                            // Enabled only for real https links; clicking the
                            // ROW with a bad link shows the warning (see below).
                            enabled: root.isAllowedDownloadUrl(modelData.url)
                            onClicked: {
                                if (root.isAllowedDownloadUrl(modelData.url || ""))
                                    Backend.openExternal(modelData.url)
                            }
                        }
                    }

                    MouseArea {
                        id: downloadMouseArea
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: root.isAllowedDownloadUrl(modelData.url) ? Qt.PointingHandCursor : Qt.ArrowCursor
                        z: Theme.zUnder
                        // The whole row opens the link when the URL is valid;
                        // an invalid/blank URL explains itself instead of
                        // silently doing nothing.
                        onClicked: {
                            var url = modelData.url || ""
                            if (root.isAllowedDownloadUrl(url))
                                Backend.openExternal(url)
                            else
                                Notifier.push(qsTr("Download link unavailable"), qsTr("Only https links can be opened."), "warning")
                        }
                    }
                }
            }

            ColumnLayout {
                visible: Backend.downloadsLoading
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.margins: 32
                spacing: Theme.spacingLg
                HexBadge {
                    Layout.alignment: Qt.AlignHCenter
                    size: 54
                    iconName: "download"
                    iconSize: 22
                    lineColor: Colors.accent30
                    fillColor: Colors.accent10
                    iconColor: Colors.accent
                }
                Spinner {
                    Layout.alignment: Qt.AlignHCenter
                    running: true
                }
                Text {
                    text: qsTr("Loading your resource library")
                    color: Colors.textSecondary
                    font.family: Theme.fontUi.family
                    font.pixelSize: Theme.fontUi.pixelSize
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                }
            }

            // Real error state: the request failed on a REACHABLE backend —
            // distinct from offline and from "genuinely empty".
            EmptyState {
                visible: !Backend.downloadsLoading && Backend.reachable
                         && Backend.downloadsError.length > 0
                         && (!Backend.downloadsModel || Backend.downloadsModel.length === 0)
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.margins: 32
                iconName: "alert-circle"
                badgeSize: 54
                title: qsTr("Couldn't load your downloads")
                body: Backend.downloadsError
                actionText: qsTr("Retry")
                onAction: Backend.fetchDownloads()
            }

            EmptyState {
                visible: !Backend.downloadsLoading && (!Backend.downloadsModel || Backend.downloadsModel.length === 0)
                         && !(Backend.reachable && Backend.downloadsError.length > 0)
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.margins: 32
                iconName: Backend.reachable ? "download" : "alert-circle"
                badgeSize: 54
                title: Backend.reachable ? qsTr("No downloads yet") : qsTr("The library is offline")
                body: Backend.reachable
                      ? qsTr("Finished recordings, exports, and shared resources appear here.")
                      : qsTr("Reconnect to the LiveMorph service, then try loading the library again.")
                actionText: qsTr("Refresh")
                onAction: Backend.fetchDownloads()
            }

            Rectangle {
                Layout.fillWidth: true
                Layout.preferredHeight: 60
                color: Colors.surfaceRaised

                Rectangle {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    height: 1
                    color: Colors.surfaceBorder
                }

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 24
                    anchors.rightMargin: 20
                    spacing: Theme.spacingSm
                    Text {
                        Layout.fillWidth: true
                        text: Backend.downloadsModel && Backend.downloadsModel.length > 0
                              ? qsTr("%n file(s)", "", Backend.downloadsModel.length)
                              : qsTr("RESOURCE LIBRARY")
                        color: Colors.textMuted
                        font.family: Theme.fontMono.family
                        font.pixelSize: Theme.fontMonoTiny.pixelSize
                        elide: Text.ElideRight
                    }
                    GhostButton {
                        iconName: "refresh"
                        text: qsTr("Refresh")
                        enabled: !Backend.downloadsLoading
                        onClicked: Backend.fetchDownloads()
                    }
                    SecondaryButton {
                        text: qsTr("Done")
                        onClicked: App.closeDownloads()
                    }
                }
            }
        }
    }
}
