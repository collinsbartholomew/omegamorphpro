import QtQuick

QtObject {
    id: root

    readonly property string batchUnavailableReason: qsTr("Batch generation is unavailable until the Rust backend exposes a supported job contract.")
    readonly property string realtimeStreamPath: "/api/v1/realtime/v1/stream"
    readonly property var realtime: createVersion("realtime")
    readonly property var batch: createVersion("batch")
    readonly property var realtimeVersions: [realtime]
    readonly property var batchVersions: [batch]
    readonly property var realtimeExamples: [
        "qrc:/models/realtime/lucy-restyle/01-podcast-mic.mp4",
        "qrc:/models/realtime/lucy-restyle/02-home-office-webcam.mp4",
        "qrc:/models/realtime/lucy-restyle/03-founder-pitch.mp4"
    ]
    readonly property var aboutClips: [
        "qrc:/models/about/lucy-restyle/01.mp4",
        "qrc:/models/about/lucy-restyle/02.mp4",
        "qrc:/models/about/lucy-restyle/03.mp4"
    ]
    readonly property var pricing: [
        {
            mode: qsTr("Realtime"),
            resolution: "720p",
            credits: 1,
            unit: qsTr("per 1s")
        },
        {
            mode: qsTr("Batch"),
            resolution: "720p",
            credits: 1,
            unit: qsTr("per 1s")
        }
    ]
    readonly property var registry: ({
        id: "lucy-restyle",
        family: "lucy-restyle",
        title: qsTr("Lucy Restyle"),
        description: qsTr("Restyle video with text prompts"),
        realtimePageGroup: "lucy-restyle-live",
        batchPageGroup: "lucy-restyle-v2v",
        aboutHeadline: qsTr("Lucy Restyle"),
        aboutDescription: qsTr("Lucy Restyle is a zero-latency, autoregressive video model - generating video infinitely and in real time. It allows restyling of any video, instantly adapts to input and keeps temporal coherence."),
        batchAboutDescription: qsTr("Apply a new visual style to entire videos - not just short scenes. LSD Long-Form supports videos of any length up to 30 minutes, making it easy to restyle full videos from start to finish in a single workflow."),
        realtimeDescription: qsTr("Restyle video in realtime"),
        batchDescription: qsTr("Long-Form Video Restyling"),
        defaultVersion: "lucy-restyle-2",
        defaultRealtimeVersion: "lucy-restyle-2",
        defaultBatchVersion: "lucy-restyle-2",
        defaultPrompt: qsTr("Anime style"),
        playgroundTitle: qsTr("Live Video Restyling - Lucy Restyle Live"),
        playgroundDescription: qsTr("Transform video in realtime with AI-powered style transfer"),
        promptRequired: true,
        promptOrReferenceRequired: false,
        referenceRequired: false,
        promptRequirement: qsTr("A prompt is required for the selected model."),
        promptPlaceholder: qsTr("Describe the style (e.g. Cyberpunk city)"),
        presetFamily: "lucy-restyle",
        presetKind: "restyle",
        heroVideo: "qrc:/homepage/models/lucy-restyle.webm",
        preview: "qrc:/homepage/models/lucy-restyle.webm",
        poster: "qrc:/homepage/models/lucy-restyle.webp",
        icon: "qrc:/icons/models/v2/lucy-restyle-live.svg",
        hoverIcon: "qrc:/icons/models/v2/lucy-restyle-live-hover.svg",
        iconHover: "qrc:/icons/models/v2/lucy-restyle-live-hover.svg",
        realtimeExamples: root.realtimeExamples,
        aboutClips: root.aboutClips,
        media: {
            preview: "qrc:/homepage/models/lucy-restyle.webm",
            poster: "qrc:/homepage/models/lucy-restyle.webp",
            icon: "qrc:/icons/models/v2/lucy-restyle-live.svg",
            hoverIcon: "qrc:/icons/models/v2/lucy-restyle-live-hover.svg",
            realtimeExamples: root.realtimeExamples,
            aboutClips: root.aboutClips
        },
        versions: [realtime, batch],
        realtimeVersions: root.realtimeVersions,
        batchVersions: root.batchVersions,
        pricing: root.pricing,
        pricingDescription: qsTr("Video models are charged per second of generated video. Final cost depends on video duration and selected resolution.")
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

    function sessionStartEndpoint(modelId) {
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
                parameter("tier", "enumeration", "body", false, qsTr("Speed selection: standard; fast/HD is unavailable for this model."), "standard", ["standard"])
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
                parameter("stream", "videoStream", "media", true, qsTr("Native 1280x704 WebRTC video stream at 30 frames per second."))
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
                parameter("prompt", "string", "message", true, qsTr("Style transformation description"), "", [], 3500),
                parameter("enhance_prompt", "boolean", "message", false, qsTr("Requests server-side prompt enhancement."), "false")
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

    function realtimeApi(modelId) {
        return {
            documentationKey: modelId + "|realtime",
            summary: qsTr("Realtime operations use session-start credentials, the Decart SDK stream route, and the billing tier bound to the session intent."),
            endpoints: [sessionStartEndpoint(modelId), signalingEndpoint(modelId), promptEndpoint(), sessionEndEndpoint()]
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

    function createVersion(surface) {
        const realtimeSurface = surface === "realtime"
        return {
            id: "lucy-restyle-2",
            key: "lucy-restyle-2|" + surface,
            family: "lucy-restyle",
            surface: surface,
            pageGroup: realtimeSurface ? "lucy-restyle-live" : "lucy-restyle-v2v",
            title: qsTr("Lucy Restyle"),
            description: realtimeSurface ? qsTr("Restyle video in realtime") : qsTr("Long-Form Video Restyling"),
            versionLabel: "",
            dropdownLabel: qsTr("Lucy Restyle"),
            dropdownDescription: realtimeSurface ? qsTr("Restyle video in realtime") : qsTr("Long-Form Video Restyling"),
            generationKind: realtimeSurface ? "stream" : "queue",
            output: "video",
            creditRates: [
                {
                    resolution: "720p",
                    standardCreditsPerSecond: 1,
                    fastCreditsPerSecond: null
                }
            ],
            supportsReferenceImages: false,
            supportsFastMode: false,
            supportsEnhancePrompt: true,
            promptRequired: true,
            promptOrReferenceRequired: false,
            referenceRequired: false,
            generationSupported: realtimeSurface,
            generationDisabledReason: realtimeSurface ? "" : root.batchUnavailableReason,
            maximumPromptCharacters: 3500,
            api: realtimeSurface ? realtimeApi("lucy-restyle-2") : batchApi("lucy-restyle-2")
        }
    }
}
