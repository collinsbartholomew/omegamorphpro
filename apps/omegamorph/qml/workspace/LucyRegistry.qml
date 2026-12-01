import QtQuick

QtObject {
    id: root

    readonly property string batchUnavailableReason: qsTr("Batch generation is unavailable until the Rust backend exposes a supported job contract.")
    readonly property string realtimeStreamPath: "/api/v1/realtime/v1/stream"
    readonly property int referenceImageMaximumBytes: 6 * 1024 * 1024
    readonly property var realtime26: realtimeVersion("2.6", qsTr("Latest quality with reference image support"), 4, true)
    readonly property var realtime25: realtimeVersion("2.5", qsTr("Previous-generation quality with reference image support"), 4, true)
    readonly property var realtime21: realtimeVersion("2.1", qsTr("Previous-generation video editing"), null, false)
    readonly property var batch26: batchVersion("2.6", qsTr("Latest long video editing"))
    readonly property var batch25: batchVersion("2.5", qsTr("Previous-generation long video editing (Lucy 2.5)"))
    readonly property var batch21: batchVersion("2.1", qsTr("Previous-generation long video editing"))
    readonly property var realtimeVersions: [realtime26, realtime25, realtime21]
    readonly property var batchVersions: [batch26, batch25, batch21]
    readonly property var pricing: [
        {
            mode: qsTr("Realtime"),
            resolution: "720p",
            credits: 2,
            unit: qsTr("per 1s")
        },
        {
            mode: qsTr("Lucy 2.6 (Realtime) · Fast mode, Lucy 2.5 (Realtime) · Fast mode"),
            resolution: "720p",
            credits: 4,
            unit: qsTr("per 1s")
        },
        {
            mode: qsTr("Batch"),
            resolution: "720p",
            credits: 4,
            unit: qsTr("per 1s")
        }
    ]
    readonly property var registry: ({
        id: "lucy",
        family: "lucy",
        title: qsTr("Lucy"),
        description: qsTr("Edit video with controlled, targeted prompts"),
        realtimePageGroup: "lucy-edit-live",
        batchPageGroup: "lucy-edit-2",
        aboutHeadline: qsTr("Lucy"),
        aboutDescription: qsTr("Lucy enables targeted video edits, modifying specific elements while preserving the rest. Edit infinite long videos in realtime, with zero latency, and see your changes as you type."),
        batchAboutDescription: qsTr("Edit entire videos with text prompts and optional reference images. Lucy supports videos up to 30 minutes, making it easy to edit full videos from start to finish in a single workflow."),
        realtimeDescription: qsTr("Edit video in realtime with controlled, targeted prompts"),
        batchDescription: qsTr("Long-Form Video Editing"),
        defaultVersion: "lucy-2.6",
        defaultRealtimeVersion: "lucy-2.6",
        defaultBatchVersion: "lucy-2.6",
        promptRequired: true,
        promptOrReferenceRequired: false,
        referenceRequired: false,
        heroVideo: "qrc:/homepage/models/lucy-edit.webm",
        poster: "qrc:/homepage/models/lucy-edit.webp",
        icon: "qrc:/icons/models/v2/lucy-edit-live.svg",
        iconHover: "qrc:/icons/models/v2/lucy-edit-live-hover.svg",
        realtimeExamples: [
            "qrc:/models/realtime/lucy/01-warm-white-wall.mp4",
            "qrc:/models/realtime/lucy/02-window-shadow.mp4",
            "qrc:/models/realtime/lucy/03-bare-desk.mp4"
        ],
        aboutClips: [
            "qrc:/models/about/lucy/01.mp4",
            "qrc:/models/about/lucy/02.mp4",
            "qrc:/models/about/lucy/03.mp4"
        ],
        media: {
            preview: "qrc:/homepage/models/lucy-edit.webm",
            poster: "qrc:/homepage/models/lucy-edit.webp",
            icon: "qrc:/icons/models/v2/lucy-edit-live.svg",
            hoverIcon: "qrc:/icons/models/v2/lucy-edit-live-hover.svg",
            realtimeExamples: [
                "qrc:/models/realtime/lucy/01-warm-white-wall.mp4",
                "qrc:/models/realtime/lucy/02-window-shadow.mp4",
                "qrc:/models/realtime/lucy/03-bare-desk.mp4"
            ],
            aboutClips: [
                "qrc:/models/about/lucy/01.mp4",
                "qrc:/models/about/lucy/02.mp4",
                "qrc:/models/about/lucy/03.mp4"
            ]
        },
        versions: [realtime26, realtime25, realtime21, batch26, batch25, batch21],
        realtimeVersions: root.realtimeVersions,
        batchVersions: root.batchVersions,
        pricing: root.pricing,
        pricingDescription: qsTr("Video models are charged per second of generated video. Final cost depends on video duration and selected resolution."),
        fastModeDescription: qsTr("Fast mode gives realtime sessions lower latency and higher throughput; output quality is unchanged.")
    })

    function parameter(name, type, location, required, description, defaultValue, options, maximumLength, maximumBytes, nullable) {
        return {
            name: name,
            type: type,
            location: location,
            required: required,
            nullable: nullable === true,
            description: description,
            defaultValue: defaultValue === undefined ? "" : defaultValue,
            options: options === undefined ? [] : options,
            maximumLength: maximumLength === undefined ? 0 : maximumLength,
            maximumBytes: maximumBytes === undefined ? 0 : maximumBytes
        }
    }

    function endpoint(name, summary, transport, method, pathTemplate, messageType, supported, unavailableReason, parameters) {
        return {
            name: name,
            summary: summary,
            transport: transport,
            method: method,
            pathTemplate: pathTemplate,
            messageType: messageType,
            supported: supported,
            unavailableReason: unavailableReason,
            parameters: parameters
        }
    }

    function tierDescription(supportsFastMode) {
        return supportsFastMode
                ? qsTr("Speed selection: standard or HD; HD represents fast mode.")
                : qsTr("Speed selection: standard; fast/HD is unavailable for this model.")
    }

    function realtimeStreamDescription(modelId) {
        return modelId === "lucy-2.1"
                ? qsTr("Native 1088x624 WebRTC video stream at 30 frames per second.")
                : qsTr("Native 1280x720 WebRTC video stream at 30 frames per second.")
    }

    function sessionStartEndpoint(modelId, supportsFastMode) {
        return endpoint(
            qsTr("Declare realtime session"),
            qsTr("Creates a bounded realtime session intent through the configured Rust proxy."),
            "http",
            "post",
            "/api/v1/streaming/session-start",
            "",
            true,
            "",
            [
                parameter("model", "identifier", "body", true, qsTr("Registry model identifier."), modelId, [modelId]),
                parameter("character_id", "identifier", "body", false, qsTr("Optional synchronized character identifier."), "", [], 64),
                parameter("tier", "enumeration", "body", false, tierDescription(supportsFastMode), "standard", supportsFastMode ? ["standard", "hd"] : ["standard"])
            ]
        )
    }

    function signalingEndpoint(modelId) {
        return endpoint(
            qsTr("Open realtime signaling"),
            qsTr("Opens Decart SDK signaling by appending /v1/stream to the session-start realtime_base_url; LiveKit carries media."),
            "websocket",
            "connect",
            root.realtimeStreamPath,
            "",
            true,
            "",
            [
                parameter("api_key", "identifier", "query", true, qsTr("Single-use credential returned by session-start; never the user access token.")),
                parameter("model", "identifier", "query", true, qsTr("Canonical registry model identifier selected for the session intent."), modelId, [modelId]),
                parameter("user_agent", "string", "query", true, qsTr("Integration user agent appended by the Decart SDK.")),
                parameter("stream", "videoStream", "media", true, realtimeStreamDescription(modelId))
            ]
        )
    }

    function promptEndpoint() {
        return endpoint(
            qsTr("Submit prompt"),
            qsTr("Updates the live edit prompt after signaling is connected."),
            "websocket",
            "message",
            root.realtimeStreamPath,
            "prompt",
            true,
            "",
            [
                parameter("prompt", "string", "message", true, qsTr("Edit description for live transformation."), "", [], 3500),
                parameter("enhance_prompt", "boolean", "message", false, qsTr("Requests server-side prompt enhancement."), "false")
            ]
        )
    }

    function referenceEndpoint() {
        return endpoint(
            qsTr("Set reference image"),
            qsTr("Sets or clears the live editing reference image."),
            "websocket",
            "message",
            root.realtimeStreamPath,
            "set_image",
            true,
            "",
            [
                parameter("image_data", "imageBase64", "message", false, qsTr("Raw base64 JPEG, PNG, or WebP data; null clears the reference."), "", [], 0, root.referenceImageMaximumBytes, true),
                parameter("enhance_prompt", "boolean", "message", false, qsTr("Requests server-side prompt enhancement."), "false"),
                parameter("prompt", "string", "message", false, qsTr("Optional prompt applied with the reference image."), "", [], 3500)
            ]
        )
    }

    function sessionEndEndpoint() {
        return endpoint(
            qsTr("End realtime session"),
            qsTr("Performs idempotent realtime session cleanup through the configured Rust proxy."),
            "http",
            "post",
            "/api/v1/streaming/end",
            "",
            true,
            "",
            [
                parameter("session_id", "identifier", "body", true, qsTr("Realtime session intent identifier.")),
                parameter("reason", "string", "body", false, qsTr("Optional bounded local disconnect reason."), "", [], 128)
            ]
        )
    }

    function realtimeApi(modelId, supportsReferenceImages, supportsFastMode) {
        const endpoints = [sessionStartEndpoint(modelId, supportsFastMode), signalingEndpoint(modelId), promptEndpoint()]
        if (supportsReferenceImages)
            endpoints.push(referenceEndpoint())
        endpoints.push(sessionEndEndpoint())
        return {
            documentationKey: modelId + "|realtime",
            summary: qsTr("Realtime operations use session-start credentials, the Decart SDK stream route, and the billing tier bound to the session intent."),
            endpoints: endpoints
        }
    }

    function batchApi(modelId) {
        return {
            documentationKey: modelId + "|batch",
            summary: root.batchUnavailableReason,
            endpoints: [
                endpoint(
                    qsTr("Submit batch generation"),
                    root.batchUnavailableReason,
                    "unavailable",
                    "none",
                    "",
                    "",
                    false,
                    root.batchUnavailableReason,
                    []
                )
            ]
        }
    }

    function creditRate(standardCredits, fastCredits) {
        return {
            resolution: "720p",
            standardCreditsPerSecond: standardCredits,
            fastCreditsPerSecond: fastCredits
        }
    }

    function realtimeVersion(number, dropdownDescription, fastCredits, supportsReferenceImages) {
        const modelId = "lucy-" + number
        const supportsFastMode = fastCredits !== null && fastCredits !== undefined
        return {
            id: modelId,
            key: modelId + "|realtime",
            family: "lucy",
            surface: "realtime",
            pageGroup: "lucy-edit-live",
            title: qsTr("Lucy"),
            description: qsTr("Edit video in realtime with controlled, targeted prompts"),
            versionLabel: number,
            dropdownLabel: qsTr("Lucy %1").arg(number),
            dropdownDescription: dropdownDescription,
            generationKind: "stream",
            output: "video",
            creditRates: [creditRate(2, fastCredits)],
            supportsReferenceImages: supportsReferenceImages,
            supportsFastMode: supportsFastMode,
            supportsEnhancePrompt: true,
            promptRequired: true,
            promptOrReferenceRequired: false,
            referenceRequired: false,
            generationSupported: true,
            generationDisabledReason: "",
            maximumPromptCharacters: 3500,
            api: realtimeApi(modelId, supportsReferenceImages, supportsFastMode)
        }
    }

    function batchVersion(number, dropdownDescription) {
        const modelId = "lucy-" + number
        return {
            id: modelId,
            key: modelId + "|batch",
            family: "lucy",
            surface: "batch",
            pageGroup: "lucy-edit-2",
            title: qsTr("Lucy"),
            description: qsTr("Long-Form Video Editing"),
            versionLabel: number,
            dropdownLabel: qsTr("Lucy %1").arg(number),
            dropdownDescription: dropdownDescription,
            generationKind: "queue",
            output: "video",
            creditRates: [creditRate(4, null)],
            supportsReferenceImages: true,
            supportsFastMode: false,
            supportsEnhancePrompt: true,
            promptRequired: false,
            promptOrReferenceRequired: true,
            referenceRequired: false,
            generationSupported: false,
            generationDisabledReason: root.batchUnavailableReason,
            maximumPromptCharacters: 3500,
            api: batchApi(modelId)
        }
    }
}
