pragma ComponentBehavior: Bound
import OmegaMorph
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts

Item {
    id: root

    property string modelFamily: ""
    property string surface: "realtime"
    property var modelVersion: null
    property var selectedVersion: null
    property string currentVersion: ""
    property var registry: null
    property var realtimeExamples: []
    property bool loading: false
    property string error: ""

    property string selectedApiSurface: root.surfaceKey === "batch" ? "batch" : "realtime"
    property string codeLanguage: "typescript"
    property bool codeCopied: false

    readonly property bool compact: width < Metrics.mobileBreakpoint
    readonly property bool wide: width >= Metrics.tabletBreakpoint
    readonly property string surfaceKey: root.surface.toLowerCase()
    readonly property string contractSurfaceKey: root.selectedApiSurface === "batch" ? "batch" : "realtime"
    readonly property bool batchSurface: root.contractSurfaceKey === "batch"
    readonly property string surfaceLabel: root.batchSurface ? qsTr("Batch") : qsTr("Realtime")
    readonly property var resolvedVersion: resolveVersion()
    readonly property var apiDoc: root.resolvedVersion !== null && root.resolvedVersion !== undefined
                                  && root.resolvedVersion.api !== undefined
                                  && root.resolvedVersion.api !== null ? root.resolvedVersion.api : null
    readonly property var endpoints: root.apiDoc !== null ? root.list(root.apiDoc.endpoints) : []
    readonly property int endpointCount: root.endpoints.length
    readonly property string apiSummary: root.apiDoc !== null ? text(root.apiDoc.summary, "") : ""
    readonly property string headerLabel: {
        if (root.resolvedVersion === null)
            return ""
        const dropdown = text(root.resolvedVersion.dropdownLabel, "")
        if (dropdown.length > 0)
            return dropdown
        const title = text(root.resolvedVersion.title, "")
        const label = text(root.resolvedVersion.versionLabel, "")
        if (title.length > 0 && label.length > 0)
            return label.indexOf(title) >= 0 ? label : title + " " + label
        return title.length > 0 ? title : label
    }
    readonly property string modelIdLabel: root.resolvedVersion !== null
                                            ? text(root.resolvedVersion.id, root.modelFamily) : root.modelFamily
    readonly property string streamSize: streamSizeFor(root.modelIdLabel)
    readonly property bool generationBlocked: root.resolvedVersion !== null
                                               && root.resolvedVersion.generationSupported === false
    readonly property string blockedReason: {
        if (!root.generationBlocked)
            return ""
        const direct = text(root.resolvedVersion.generationDisabledReason, "")
        if (direct.length > 0)
            return direct
        for (let i = 0; i < root.endpoints.length; ++i) {
            const reason = text(root.endpoints[i].unavailableReason, "")
            if (reason.length > 0)
                return reason
        }
        return ""
    }
    readonly property string batchUnavailableText: root.blockedReason.length > 0
            ? root.blockedReason
            : qsTr("Batch generation is unavailable until the Rust backend exposes a supported job contract.")
    readonly property var allVersionsList: allVersions()
    readonly property bool hasRealtime: hasSurface("realtime")
    readonly property bool hasBatch: hasSurface("batch")
    readonly property bool showSurfaceToggle: root.hasRealtime && root.hasBatch
    readonly property string codeLanguageLabel: {
        if (root.codeLanguage === "python")
            return qsTr("Python")
        if (root.codeLanguage === "curl")
            return qsTr("curl")
        return qsTr("TypeScript")
    }
    readonly property bool loadingVisible: root.loading
    readonly property bool errorVisible: !root.loading && root.error.length > 0
    readonly property bool emptyVisible: !root.loading && root.error.length === 0 && root.resolvedVersion === null
    readonly property bool contentVisible: !root.loading && root.error.length === 0 && root.resolvedVersion !== null

    Accessible.role: Accessible.Grouping
    Accessible.name: qsTr("Model API documentation for %1").arg(root.headerLabel.length > 0 ? root.headerLabel : root.modelFamily)

    function text(value, fallback) {
        return value === undefined || value === null || value === "" ? fallback : String(value)
    }

    function list(value) {
        return value !== null && value !== undefined && typeof value === "object"
                && typeof value.length === "number" ? value : []
    }

    function lower(value) {
        return text(value, "").toLowerCase()
    }

    function versionSurface(value) {
        if (value === null || value === undefined || typeof value !== "object")
            return "realtime"
        const surfaceValue = value.surface !== undefined ? value.surface : value.mode !== undefined ? value.mode : value.generationKind
        const name = text(surfaceValue, "realtime").toLowerCase()
        return name === "batch" || name === "queue" ? "batch" : "realtime"
    }

    function allVersions() {
        const reg = root.registry
        if (reg === null || reg === undefined || typeof reg !== "object")
            return []
        if (reg.length !== undefined)
            return reg
        if (reg.versions !== undefined && reg.versions !== null && reg.versions.length !== undefined)
            return reg.versions
        return []
    }

    function hasSurface(surfaceKey) {
        const all = root.allVersionsList
        for (let i = 0; i < all.length; ++i) {
            if (versionSurface(all[i]) === surfaceKey)
                return true
        }
        return false
    }

    function resolveVersion() {
        const surfaceKey = root.contractSurfaceKey
        const direct = [root.modelVersion, root.selectedVersion]
        for (let i = 0; i < direct.length; ++i) {
            const candidate = direct[i]
            if (candidate !== null && candidate !== undefined && typeof candidate === "object"
                    && candidate.length === undefined && versionSurface(candidate) === surfaceKey)
                return candidate
        }
        if (root.currentVersion.length > 0) {
            const byKey = lookupVersion(root.currentVersion, surfaceKey)
            if (byKey !== null)
                return byKey
        }
        if (typeof root.modelVersion === "string" && root.modelVersion.length > 0) {
            const byId = lookupVersion(root.modelVersion, surfaceKey)
            if (byId !== null)
                return byId
        }
        const all = root.allVersionsList
        for (let i = 0; i < all.length; ++i) {
            if (versionSurface(all[i]) === surfaceKey)
                return all[i]
        }
        return all.length > 0 ? all[0] : null
    }

    function lookupVersion(key, surfaceKey) {
        const reg = root.registry
        if (reg === null || reg === undefined || typeof reg !== "object")
            return null
        let id = key
        let wantedSurface = surfaceKey
        const separator = key.lastIndexOf("|")
        if (separator > 0 && separator < key.length - 1) {
            id = key.substring(0, separator)
            wantedSurface = key.substring(separator + 1).toLowerCase()
        }
        const collections = []
        if (reg.length !== undefined)
            collections.push(reg)
        if (reg.versions !== undefined && reg.versions !== null && reg.versions.length !== undefined)
            collections.push(reg.versions)
        for (let c = 0; c < collections.length; ++c) {
            const collection = collections[c]
            for (let i = 0; i < collection.length; ++i) {
                const item = collection[i]
                if (item !== null && typeof item === "object" && text(item.id, "") === id
                        && versionSurface(item) === wantedSurface)
                    return item
            }
        }
        if (reg.length === undefined) {
            for (const name in reg) {
                const item = reg[name]
                if (item !== null && typeof item === "object" && item.length === undefined
                        && text(item.id, "") === id && versionSurface(item) === wantedSurface)
                    return item
            }
        }
        return null
    }

    function transportLabel(value) {
        switch (lower(value)) {
        case "http":
            return "HTTP"
        case "websocket":
            return "WebSocket"
        case "unavailable":
            return qsTr("Unavailable")
        default:
            return text(value, "")
        }
    }

    function methodLabel(value) {
        switch (lower(value)) {
        case "post":
            return "POST"
        case "connect":
            return "CONNECT"
        case "message":
            return "MESSAGE"
        default:
            return ""
        }
    }

    function typeLabel(value) {
        switch (lower(value)) {
        case "identifier":
            return "identifier"
        case "string":
            return "string"
        case "boolean":
            return "boolean"
        case "enumeration":
            return "enum"
        case "videostream":
            return qsTr("video stream")
        case "imagebase64":
            return qsTr("base64 image")
        default:
            return text(value, "")
        }
    }

    function locationLabel(value) {
        switch (lower(value)) {
        case "body":
            return "body"
        case "query":
            return "query"
        case "message":
            return "message"
        case "media":
            return "media"
        default:
            return text(value, "")
        }
    }

    function streamSizeFor(modelId) {
        const id = text(modelId, "").toLowerCase()
        if (id === "lucy-2.1")
            return "1088x624"
        if (id.indexOf("lucy-restyle") === 0)
            return "1280x704"
        return "1280x720"
    }

    function displayRequestLine(endpoint) {
        const path = text(endpoint.pathTemplate, "")
        const messageType = text(endpoint.messageType, "")
        if (path.indexOf("/api/v1/realtime?") >= 0)
            return qsTr("client.realtime.connect(stream, { model: \"%1\" }) with the realtime_base_url and single-use api_key returned by session-start").arg(root.modelIdLabel)
        if (lower(endpoint.transport) === "websocket" && lower(endpoint.method) === "message") {
            if (messageType === "prompt")
                return "session.setPrompt(prompt, enhance)"
            if (messageType === "set_image")
                return "session.setImage(imageBase64, { prompt, enhance })"
            if (messageType.length > 0)
                return qsTr("Send message \"%1\" on the realtime session").arg(messageType)
        }
        const method = methodLabel(endpoint.method)
        if (method.length > 0 && path.length > 0)
            return method + " " + path
        if (path.length > 0)
            return path
        return messageType
    }

    function parameterDescription(parameter) {
        return text(parameter.description, "").split("1280x720").join(root.streamSize)
    }

    function defaultText(parameter) {
        const fallback = qsTr("—")
        const value = text(parameter.defaultValue, "")
        const options = list(parameter.options)
        if (options.length > 0) {
            let joined = ""
            for (let i = 0; i < options.length; ++i)
                joined += (i > 0 ? ", " : "") + String(options[i])
            return value.length > 0 ? value + " (" + joined + ")" : joined
        }
        return value.length > 0 ? value : fallback
    }

    function limitText(parameter) {
        const parts = []
        if (Number(parameter.maximumLength) > 0)
            parts.push(qsTr("max %1 characters").arg(Number(parameter.maximumLength)))
        if (Number(parameter.maximumBytes) > 0)
            parts.push(qsTr("max %1").arg(formatBytes(parameter.maximumBytes)))
        return parts.join(" · ")
    }

    function formatBytes(bytes) {
        const value = Number(bytes)
        if (!isFinite(value) || value <= 0)
            return ""
        if (value >= 1048576)
            return qsTr("%1 MiB").arg(Math.round(value / 1048576))
        if (value >= 1024)
            return qsTr("%1 KiB").arg(Math.round(value / 1024))
        return qsTr("%1 bytes").arg(value)
    }

    function codeSample(language) {
        const model = root.modelIdLabel
        if (language === "python")
            return 'import json\n'
                + 'import urllib.request\n\n'
                + 'request = urllib.request.Request(\n'
                + '    "/api/v1/streaming/session-start",\n'
                + '    data=json.dumps({ "model": "' + model + '", "tier": "standard" }).encode(),\n'
                + '    headers={\n'
                + '        "Authorization": "Bearer <short-lived-user-access-token>",\n'
                + '        "Content-Type": "application/json",\n'
                + '        "X-Frontend-Id": "<frontend-id>",\n'
                + '        "X-Client-Product": "<client-product>",\n'
                + '        "X-Device-Id": "<device-id>"\n'
                + '    },\n'
                + '    method="POST"\n'
                + ')\n'
                + 'with urllib.request.urlopen(request) as response:\n'
                + '    session = json.load(response)\n'
                + 'print(session["realtime_base_url"], session["api_key"])'
        if (language === "curl")
            return 'curl -X POST "/api/v1/streaming/session-start" \\\n'
                + '  -H "Authorization: Bearer <short-lived-user-access-token>" \\\n'
                + '  -H "Content-Type: application/json" \\\n'
                + '  -H "X-Frontend-Id: <frontend-id>" \\\n'
                + '  -H "X-Client-Product: <client-product>" \\\n'
                + '  -H "X-Device-Id: <device-id>" \\\n'
                + '  -d \'{"model": "' + model + '", "tier": "standard"}\''
        return 'const response = await fetch("/api/v1/streaming/session-start", {\n'
            + '  method: "POST",\n'
            + '  headers: {\n'
            + '    "Authorization": "Bearer <short-lived-user-access-token>",\n'
            + '    "Content-Type": "application/json",\n'
            + '    "X-Frontend-Id": "<frontend-id>",\n'
            + '    "X-Client-Product": "<client-product>",\n'
            + '    "X-Device-Id": "<device-id>"\n'
            + '  },\n'
            + '  body: JSON.stringify({ model: "' + model + '", tier: "standard" })\n'
            + '})\n'
            + 'const session = await response.json()\n'
            + 'console.log(session.realtime_base_url, session.api_key)'
    }

    function copyCodeSample() {
        Platform.copyText(root.codeSample(root.codeLanguage))
        root.codeCopied = true
    }

    readonly property var codeLanguages: [
        { value: "typescript", label: qsTr("TypeScript") },
        { value: "python", label: qsTr("Python") },
        { value: "curl", label: qsTr("curl") }
    ]

    BusyIndicator {
        anchors.centerIn: parent
        visible: root.loadingVisible
        running: root.loading
        size: Metrics.spacing2xl
        text: qsTr("Loading API documentation")
    }

    ErrorState {
        anchors.centerIn: parent
        visible: root.errorVisible
        width: Math.min(480, Math.max(0, root.width - 2 * Metrics.spacingXl))
        title: qsTr("API documentation unavailable")
        message: root.error
        showRetry: false
    }

    EmptyState {
        anchors.centerIn: parent
        visible: root.emptyVisible
        width: Math.min(480, Math.max(0, root.width - 2 * Metrics.spacingXl))
        title: qsTr("No API documentation")
        body: qsTr("This selection has no API contract to show.")
    }

    Flickable {
        id: scroll

        anchors.fill: parent
        visible: root.contentVisible
        clip: true
        contentWidth: width
        contentHeight: contentColumn.height + 2 * Metrics.spacingXl
        flickableDirection: Flickable.VerticalFlick
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height

        ScrollBar.vertical: StyledScrollBar {
            thin: true
            accessibleName: qsTr("API documentation scroll bar")
        }

        ColumnLayout {
            id: contentColumn

            x: Metrics.spacingLg
            y: Metrics.spacingXl
            width: Math.max(0, scroll.width - 2 * Metrics.spacingLg)
            spacing: Metrics.spacingXl

            RowLayout {
                Layout.fillWidth: true
                spacing: Metrics.spacingLg

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: Metrics.spacingXs

                    Text {
                        Layout.fillWidth: true
                        text: root.headerLabel.length > 0 ? root.headerLabel : qsTr("Model API")
                        font: Theme.fontTitle
                        color: Colors.foreground
                        wrapMode: Text.Wrap
                        textFormat: Text.PlainText

                        Accessible.role: Accessible.Heading
                        Accessible.name: text
                    }

                    Text {
                        Layout.fillWidth: true
                        visible: root.apiSummary.length > 0
                        text: root.apiSummary
                        color: Colors.mutedForeground
                        font: Theme.fontBody
                        wrapMode: Text.Wrap
                        textFormat: Text.PlainText
                    }
                }

                Badge {
                    text: root.surfaceLabel
                    variant: "secondary"
                }
            }

            Text {
                Layout.fillWidth: true
                visible: root.modelIdLabel.length > 0
                text: root.modelIdLabel
                color: Colors.mutedForeground
                font: Theme.fontMonoSmall
                textFormat: Text.PlainText
                Accessible.ignored: true
            }

            SegmentedControl {
                Layout.fillWidth: false
                visible: root.showSurfaceToggle
                model: [
                    { value: "realtime", label: qsTr("Realtime") },
                    { value: "batch", label: qsTr("Batch") }
                ]
                currentValue: root.contractSurfaceKey
                variant: "pills"
                accessibleName: qsTr("API surface")
                onActivated: function(value) {
                    root.selectedApiSurface = String(value)
                    root.codeCopied = false
                }
            }

            Card {
                Layout.fillWidth: true
                visible: root.generationBlocked

                RowLayout {
                    anchors.fill: parent
                    spacing: Metrics.spacingMd

                    Icon {
                        name: "warning"
                        size: Metrics.iconMd
                        color: Colors.destructive
                        Accessible.ignored: true
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: Metrics.spacingXs

                        Text {
                            Layout.fillWidth: true
                            text: qsTr("Generation unavailable for this surface")
                            color: Colors.foreground
                            font: Theme.fontStrong
                            wrapMode: Text.Wrap
                            textFormat: Text.PlainText
                        }

                        Text {
                            Layout.fillWidth: true
                            text: root.blockedReason
                            color: Colors.mutedForeground
                            font: Theme.fontBody
                            wrapMode: Text.Wrap
                            textFormat: Text.PlainText
                        }
                    }
                }
            }

            Card {
                Layout.fillWidth: true
                visible: root.batchSurface

                RowLayout {
                    anchors.fill: parent
                    spacing: Metrics.spacingMd

                    Icon {
                        name: "warning"
                        size: Metrics.iconMd
                        color: Colors.destructive
                        Accessible.ignored: true
                    }

                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: Metrics.spacingXs

                        Text {
                            Layout.fillWidth: true
                            text: qsTr("Batch generation is unavailable")
                            color: Colors.foreground
                            font: Theme.fontStrong
                            wrapMode: Text.Wrap
                            textFormat: Text.PlainText
                        }

                        Text {
                            Layout.fillWidth: true
                            text: root.batchUnavailableText
                            color: Colors.mutedForeground
                            font: Theme.fontBody
                            wrapMode: Text.Wrap
                            textFormat: Text.PlainText
                        }
                    }
                }
            }

            GridLayout {
                Layout.fillWidth: true
                columns: root.wide && !root.batchSurface ? 2 : 1
                columnSpacing: Metrics.spacingXl
                rowSpacing: Metrics.spacingXl

                Card {
                    Layout.fillWidth: true
                    Layout.preferredWidth: root.wide && !root.batchSurface
                            ? Math.max(300, Math.floor((contentColumn.width - Metrics.spacingXl) * 0.42)) : 0
                    visible: !root.batchSurface

                    ColumnLayout {
                        anchors.fill: parent
                        spacing: Metrics.spacingMd

                        Flow {
                            Layout.fillWidth: true
                            spacing: Metrics.spacingMd

                            Text {
                                text: qsTr("Example")
                                font: Theme.fontStrong
                                color: Colors.foreground
                                textFormat: Text.PlainText
                            }

                            SegmentedControl {
                                model: root.codeLanguages
                                currentValue: root.codeLanguage
                                variant: "pills"
                                accessibleName: qsTr("Code example language")
                                onActivated: function(value) {
                                    root.codeLanguage = String(value)
                                    root.codeCopied = false
                                }
                            }

                            GhostButton {
                                text: root.codeCopied ? qsTr("Copied") : qsTr("Copy")
                                iconText: root.codeCopied ? "check" : ""
                                accessibleName: qsTr("Copy code example")
                                onClicked: root.copyCodeSample()
                            }
                        }

                        Text {
                            Layout.fillWidth: true
                            text: root.codeSample(root.codeLanguage)
                            font: Theme.fontMonoSmall
                            color: Colors.textCloud
                            wrapMode: Text.WrapAnywhere
                            textFormat: Text.PlainText

                            Accessible.role: Accessible.StaticText
                            Accessible.name: qsTr("Code example in %1").arg(root.codeLanguageLabel)
                        }

                        Text {
                            Layout.fillWidth: true
                            visible: root.codeCopied
                            text: qsTr("Copied to clipboard.")
                            color: Colors.mutedForeground
                            font: Theme.fontSmall
                            wrapMode: Text.Wrap
                            textFormat: Text.PlainText
                        }

                        Text {
                            Layout.fillWidth: true
                            text: qsTr("The session-start response returns realtime_base_url and a single-use api_key; the native Decart SDK uses them to open the realtime stream. Prompts are sent with session.setPrompt and reference images with session.setImage, and the session ends with POST /api/v1/streaming/end.")
                            color: Colors.mutedForeground
                            font: Theme.fontSmall
                            wrapMode: Text.Wrap
                            textFormat: Text.PlainText
                        }
                    }
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: Metrics.spacingSm

                    SectionHeader {
                        Layout.fillWidth: true
                        visible: root.endpointCount > 0
                        title: qsTr("Available Endpoints")
                    }

                    Text {
                        Layout.fillWidth: true
                        visible: root.endpointCount > 0 && !root.batchSurface
                        text: root.batchSurface ? "" : qsTr("Realtime output: %1 WebRTC video stream at 30 frames per second.").arg(root.streamSize)
                        color: Colors.mutedForeground
                        font: Theme.fontSmall
                        wrapMode: Text.Wrap
                        textFormat: Text.PlainText
                    }

                    Repeater {
                        model: root.endpoints

                        Card {
                            id: endpointCard

                            required property var modelData
                            readonly property var endpoint: modelData
                            readonly property var parameters: root.list(endpoint.parameters)

                            Layout.fillWidth: true

                            ColumnLayout {
                                anchors.fill: parent
                                spacing: Metrics.spacingSm

                                GridLayout {
                                    Layout.fillWidth: true
                                    columns: root.compact ? 1 : 4
                                    columnSpacing: Metrics.spacingSm
                                    rowSpacing: Metrics.spacingSm

                                    Text {
                                        Layout.fillWidth: true
                                        text: root.text(endpointCard.endpoint.name, qsTr("Endpoint"))
                                        color: Colors.foreground
                                        font: Theme.fontStrong
                                        wrapMode: Text.Wrap
                                        textFormat: Text.PlainText
                                    }

                                    Badge {
                                        visible: root.text(endpointCard.endpoint.transport, "").length > 0
                                        variant: root.lower(endpointCard.endpoint.transport) === "unavailable" ? "destructive" : "secondary"
                                        text: root.transportLabel(endpointCard.endpoint.transport)
                                    }

                                    Badge {
                                        visible: root.methodLabel(endpointCard.endpoint.method).length > 0
                                        variant: "outline"
                                        text: root.methodLabel(endpointCard.endpoint.method)
                                    }

                                    Badge {
                                        visible: endpointCard.endpoint.supported === false
                                        variant: "destructive"
                                        text: qsTr("Unavailable")
                                    }
                                }

                                Text {
                                    Layout.fillWidth: true
                                    visible: root.text(endpointCard.endpoint.summary, "").length > 0
                                    text: root.text(endpointCard.endpoint.summary, "")
                                    color: Colors.mutedForeground
                                    font: Theme.fontBody
                                    wrapMode: Text.Wrap
                                    textFormat: Text.PlainText
                                }

                                Text {
                                    Layout.fillWidth: true
                                    visible: root.displayRequestLine(endpointCard.endpoint).length > 0
                                    text: root.displayRequestLine(endpointCard.endpoint)
                                    color: Colors.textCloud
                                    font: Theme.fontMonoSmall
                                    wrapMode: Text.WrapAnywhere
                                    textFormat: Text.PlainText
                                    Accessible.ignored: true
                                }

                                Text {
                                    Layout.fillWidth: true
                                    visible: endpointCard.endpoint.supported === false
                                             && root.text(endpointCard.endpoint.unavailableReason, "").length > 0
                                    text: root.text(endpointCard.endpoint.unavailableReason, "")
                                    color: Colors.destructive
                                    font: Theme.fontSmall
                                    wrapMode: Text.Wrap
                                    textFormat: Text.PlainText
                                }

                                Text {
                                    Layout.fillWidth: true
                                    visible: endpointCard.parameters.length > 0
                                    text: qsTr("Parameters")
                                    color: Colors.mutedForeground
                                    font: Theme.fontLabel
                                    textFormat: Text.PlainText
                                }

                                GridLayout {
                                    Layout.fillWidth: true
                                    visible: endpointCard.parameters.length > 0 && !root.compact
                                    columns: 5
                                    columnSpacing: Metrics.spacingLg
                                    rowSpacing: Metrics.spacingXs

                                    Text {
                                        Layout.preferredWidth: Metrics.apiParamColumnWidth
                                        Layout.minimumWidth: 0
                                        text: qsTr("Parameter")
                                        color: Colors.mutedForeground
                                        font: Theme.fontLabel
                                        wrapMode: Text.Wrap
                                        textFormat: Text.PlainText
                                        Accessible.ignored: true
                                    }
                                    Text {
                                        Layout.preferredWidth: Metrics.apiTypeColumnWidth
                                        Layout.minimumWidth: 0
                                        text: qsTr("Type")
                                        color: Colors.mutedForeground
                                        font: Theme.fontLabel
                                        wrapMode: Text.Wrap
                                        textFormat: Text.PlainText
                                        Accessible.ignored: true
                                    }
                                    Text {
                                        Layout.preferredWidth: Metrics.apiNarrowColumnWidth
                                        Layout.minimumWidth: 0
                                        text: qsTr("In")
                                        color: Colors.mutedForeground
                                        font: Theme.fontLabel
                                        wrapMode: Text.Wrap
                                        textFormat: Text.PlainText
                                        Accessible.ignored: true
                                    }
                                    Text {
                                        Layout.preferredWidth: Metrics.apiNarrowColumnWidth
                                        Layout.minimumWidth: 0
                                        text: qsTr("Required")
                                        color: Colors.mutedForeground
                                        font: Theme.fontLabel
                                        wrapMode: Text.Wrap
                                        textFormat: Text.PlainText
                                        Accessible.ignored: true
                                    }
                                    Text {
                                        Layout.fillWidth: true
                                        text: qsTr("Default")
                                        color: Colors.mutedForeground
                                        font: Theme.fontLabel
                                        wrapMode: Text.Wrap
                                        textFormat: Text.PlainText
                                        Accessible.ignored: true
                                    }
                                }

                                Repeater {
                                    model: endpointCard.parameters

                                    ColumnLayout {
                                        id: parameterColumn

                                        required property var modelData
                                        readonly property var parameter: modelData

                                        Layout.fillWidth: true
                                        spacing: Metrics.spacingXs

                                        GridLayout {
                                            Layout.fillWidth: true
                                            visible: !root.compact
                                            columns: 5
                                            columnSpacing: Metrics.spacingLg
                                            rowSpacing: Metrics.spacingXs

                                            Text {
                                                Layout.preferredWidth: Metrics.apiParamColumnWidth
                                                Layout.minimumWidth: 0
                                                text: root.text(parameterColumn.parameter.name, "")
                                                color: Colors.foreground
                                                font: Theme.fontMonoSmall
                                                wrapMode: Text.WrapAnywhere
                                                textFormat: Text.PlainText
                                            }
                                            Text {
                                                Layout.preferredWidth: Metrics.apiTypeColumnWidth
                                                Layout.minimumWidth: 0
                                                text: root.typeLabel(parameterColumn.parameter.type)
                                                color: Colors.foreground
                                                font: Theme.fontSmall
                                                wrapMode: Text.Wrap
                                                textFormat: Text.PlainText
                                            }
                                            Text {
                                                Layout.preferredWidth: Metrics.apiNarrowColumnWidth
                                                Layout.minimumWidth: 0
                                                text: root.locationLabel(parameterColumn.parameter.location)
                                                color: Colors.foreground
                                                font: Theme.fontSmall
                                                wrapMode: Text.Wrap
                                                textFormat: Text.PlainText
                                            }
                                            Text {
                                                Layout.preferredWidth: Metrics.apiNarrowColumnWidth
                                                Layout.minimumWidth: 0
                                                text: parameterColumn.parameter.required ? qsTr("Yes") : qsTr("No")
                                                color: parameterColumn.parameter.required ? Colors.foreground : Colors.mutedForeground
                                                font: Theme.fontSmall
                                                wrapMode: Text.Wrap
                                                textFormat: Text.PlainText
                                            }
                                            Text {
                                                Layout.fillWidth: true
                                                text: root.defaultText(parameterColumn.parameter)
                                                color: Colors.mutedForeground
                                                font: Theme.fontMonoSmall
                                                wrapMode: Text.WrapAnywhere
                                                textFormat: Text.PlainText
                                            }
                                        }

                                        RowLayout {
                                            Layout.fillWidth: true
                                            visible: root.compact
                                            spacing: Metrics.spacingSm

                                            Text {
                                                Layout.fillWidth: true
                                                text: root.text(parameterColumn.parameter.name, "")
                                                color: Colors.foreground
                                                font: Theme.fontMonoSmall
                                                wrapMode: Text.WrapAnywhere
                                                textFormat: Text.PlainText
                                            }

                                            Badge {
                                                text: parameterColumn.parameter.required ? qsTr("Required") : qsTr("Optional")
                                                variant: parameterColumn.parameter.required ? "secondary" : "outline"
                                            }
                                        }

                                        Text {
                                            Layout.fillWidth: true
                                            visible: root.compact
                                            text: qsTr("Type: %1 · In: %2").arg(root.typeLabel(parameterColumn.parameter.type), root.locationLabel(parameterColumn.parameter.location))
                                            color: Colors.foreground
                                            font: Theme.fontSmall
                                            wrapMode: Text.Wrap
                                            textFormat: Text.PlainText
                                        }

                                        Text {
                                            Layout.fillWidth: true
                                            visible: root.compact && root.defaultText(parameterColumn.parameter).length > 0
                                            text: qsTr("Default: %1").arg(root.defaultText(parameterColumn.parameter))
                                            color: Colors.mutedForeground
                                            font: Theme.fontMonoSmall
                                            wrapMode: Text.WrapAnywhere
                                            textFormat: Text.PlainText
                                        }

                                        Text {
                                            Layout.fillWidth: true
                                            visible: root.text(parameterColumn.parameter.description, "").length > 0
                                            text: root.parameterDescription(parameterColumn.parameter)
                                            color: Colors.mutedForeground
                                            font: Theme.fontSmall
                                            wrapMode: Text.Wrap
                                            textFormat: Text.PlainText
                                        }

                                        Text {
                                            Layout.fillWidth: true
                                            visible: root.limitText(parameterColumn.parameter).length > 0
                                                     || parameterColumn.parameter.nullable === true
                                            text: {
                                                const parts = []
                                                const limits = root.limitText(parameterColumn.parameter)
                                                if (limits.length > 0)
                                                    parts.push(limits)
                                                if (parameterColumn.parameter.nullable === true)
                                                    parts.push(qsTr("nullable"))
                                                let joined = ""
                                                for (let i = 0; i < parts.length; ++i)
                                                    joined += (i > 0 ? " · " : "") + parts[i]
                                                return joined
                                            }
                                            color: Colors.mutedForeground
                                            font: Theme.fontMonoTiny
                                            wrapMode: Text.Wrap
                                            textFormat: Text.PlainText
                                            Accessible.ignored: true
                                        }

                                        Rectangle {
                                            Layout.fillWidth: true
                                            Layout.preferredHeight: Metrics.dividerHeight
                                            color: Colors.divider
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}