import QtQuick

QtObject {
    id: root

    readonly property string batchUnavailableReason: qsTr("BATCH GENERATION IS UNAVAILABLE UNTIL THE RUST BACKEND EXPOSES A SUPPORTED JOB CONTRACT.")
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
    // The original Restyle page prices a single row: Resolution 720p at
    // 1 Credit per 1s. A second row would relabel the table columns.
    readonly property var pricing: [
        {
            mode: qsTr("REALTIME"),
            resolution: "720p",
            credits: 1,
            unit: qsTr("PER 1S")
        }
    ]
    readonly property var registry: ({
        id: "lucy-restyle",
        family: "lucy-restyle",
        title: qsTr("LUCY RESTYLE"),
        description: qsTr("RESTYLE VIDEO WITH TEXT PROMPTS"),
        realtimePageGroup: "lucy-restyle-live",
        batchPageGroup: "lucy-restyle-v2v",
        aboutHeadline: qsTr("LUCY RESTYLE"),
        aboutDescription: qsTr("LUCY RESTYLE IS A ZERO-LATENCY, AUTOREGRESSIVE VIDEO MODEL - GENERATING VIDEO INFINITELY AND IN REAL TIME. IT ALLOWS RESTYLING OF ANY VIDEO, INSTANTLY ADAPTS TO INPUT AND KEEPS TEMPORAL COHERENCE."),
        batchAboutDescription: qsTr("APPLY A NEW VISUAL STYLE TO ENTIRE VIDEOS - NOT JUST SHORT SCENES. LSD LONG-FORM SUPPORTS VIDEOS OF ANY LENGTH UP TO 30 MINUTES, MAKING IT EASY TO RESTYLE FULL VIDEOS FROM START TO FINISH IN A SINGLE WORKFLOW."),
        realtimeDescription: qsTr("RESTYLE VIDEO IN REALTIME"),
        batchDescription: qsTr("LONG-FORM VIDEO RESTYLING"),
        defaultVersion: "lucy-restyle-2",
        defaultRealtimeVersion: "lucy-restyle-2",
        defaultBatchVersion: "lucy-restyle-2",
        defaultPrompt: qsTr("ANIME STYLE"),
        playgroundTitle: qsTr("LIVE VIDEO RESTYLING - LUCY RESTYLE LIVE"),
        playgroundDescription: qsTr("TRANSFORM VIDEO IN REALTIME WITH AI-POWERED STYLE TRANSFER"),
        promptRequired: true,
        promptOrReferenceRequired: false,
        referenceRequired: false,
        promptRequirement: qsTr("A PROMPT IS REQUIRED FOR THE SELECTED MODEL."),
        promptPlaceholder: qsTr("DESCRIBE THE STYLE (E.G. CYBERPUNK CITY)"),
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
        pricingDescription: qsTr("VIDEO MODELS ARE CHARGED PER SECOND OF GENERATED VIDEO. FINAL COST DEPENDS ON VIDEO DURATION AND SELECTED RESOLUTION.")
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
            qsTr("DECLARE REALTIME SESSION"),
            qsTr("CREATES A BOUNDED REALTIME SESSION INTENT THROUGH THE CONFIGURED RUST PROXY."),
            "http",
            "post",
            "/api/v1/streaming/session-start",
            "",
            true,
            "",
            [
                parameter("model", "identifier", "body", true, qsTr("REGISTRY MODEL IDENTIFIER."), modelId, [modelId]),
                parameter("character_id", "identifier", "body", false, qsTr("OPTIONAL SYNCHRONIZED CHARACTER IDENTIFIER."), "", [], 64),
                parameter("tier", "enumeration", "body", false, qsTr("SPEED SELECTION: STANDARD; FAST/HD IS UNAVAILABLE FOR THIS MODEL."), "standard", ["standard"])
            ]
        )
    }

    function signalingEndpoint(modelId) {
        return endpoint(
            qsTr("OPEN REALTIME SIGNALING"),
            qsTr("OPENS DECART SDK SIGNALING BY APPENDING /v1/stream TO THE SESSION-START realtime_base_url; LIVEKIT CARRIES MEDIA."),
            "websocket",
            "connect",
            root.realtimeStreamPath,
            "",
            true,
            "",
            [
                parameter("api_key", "identifier", "query", true, qsTr("SINGLE-USE CREDENTIAL RETURNED BY SESSION-START; NEVER THE USER ACCESS TOKEN.")),
                parameter("model", "identifier", "query", true, qsTr("CANONICAL REGISTRY MODEL IDENTIFIER SELECTED FOR THE SESSION INTENT."), modelId, [modelId]),
                parameter("user_agent", "string", "query", true, qsTr("INTEGRATION USER AGENT APPENDED BY THE DECART SDK.")),
                parameter("stream", "videoStream", "media", true, qsTr("NATIVE 1280X704 WEBRTC VIDEO STREAM AT 30 FRAMES PER SECOND."))
            ]
        )
    }

    function promptEndpoint() {
        return endpoint(
            qsTr("SUBMIT PROMPT"),
            qsTr("UPDATES THE LIVE EDIT PROMPT AFTER SIGNALING IS CONNECTED."),
            "websocket",
            "message",
            root.realtimeStreamPath,
            "prompt",
            true,
            "",
            [
                parameter("prompt", "string", "message", true, qsTr("STYLE TRANSFORMATION DESCRIPTION"), "", [], 3500),
                parameter("enhance_prompt", "boolean", "message", false, qsTr("REQUESTS SERVER-SIDE PROMPT ENHANCEMENT."), "false")
            ]
        )
    }

    function sessionEndEndpoint() {
        return endpoint(
            qsTr("END REALTIME SESSION"),
            qsTr("PERFORMS IDEMPOTENT REALTIME SESSION CLEANUP THROUGH THE CONFIGURED RUST PROXY."),
            "http",
            "post",
            "/api/v1/streaming/end",
            "",
            true,
            "",
            [
                parameter("session_id", "identifier", "body", true, qsTr("REALTIME SESSION INTENT IDENTIFIER.")),
                parameter("reason", "string", "body", false, qsTr("OPTIONAL BOUNDED LOCAL DISCONNECT REASON."), "", [], 128)
            ]
        )
    }

    function realtimeApi(modelId) {
        return {
            documentationKey: modelId + "|realtime",
            summary: qsTr("REALTIME OPERATIONS USE SESSION-START CREDENTIALS, THE DECART SDK STREAM ROUTE, AND THE BILLING TIER BOUND TO THE SESSION INTENT."),
            endpoints: [sessionStartEndpoint(modelId), signalingEndpoint(modelId), promptEndpoint(), sessionEndEndpoint()]
        }
    }

    function batchApi(modelId) {
        return {
            documentationKey: modelId + "|batch",
            summary: root.batchUnavailableReason,
            endpoints: [
                endpoint(
                    qsTr("SUBMIT BATCH GENERATION"),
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
            title: qsTr("LUCY RESTYLE"),
            description: realtimeSurface ? qsTr("RESTYLE VIDEO IN REALTIME") : qsTr("LONG-FORM VIDEO RESTYLING"),
            versionLabel: "",
            dropdownLabel: qsTr("LUCY RESTYLE"),
            dropdownDescription: realtimeSurface ? qsTr("RESTYLE VIDEO IN REALTIME") : qsTr("LONG-FORM VIDEO RESTYLING"),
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
