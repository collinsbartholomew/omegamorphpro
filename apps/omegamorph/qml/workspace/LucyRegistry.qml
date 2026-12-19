import QtQuick

QtObject {
    id: root

    readonly property string batchUnavailableReason: qsTr("BATCH GENERATION IS UNAVAILABLE UNTIL THE RUST BACKEND EXPOSES A SUPPORTED JOB CONTRACT.")
    readonly property string realtimeStreamPath: "/api/v1/realtime/v1/stream"
    readonly property int referenceImageMaximumBytes: 6 * 1024 * 1024
    readonly property var realtime26: realtimeVersion("2.6", qsTr("LATEST QUALITY WITH REFERENCE IMAGE SUPPORT"), 4, true)
    readonly property var realtime25: realtimeVersion("2.5", qsTr("PREVIOUS-GENERATION QUALITY WITH REFERENCE IMAGE SUPPORT"), 4, true)
    readonly property var realtime21: realtimeVersion("2.1", qsTr("PREVIOUS-GENERATION VIDEO EDITING"), null, false)
    readonly property var batch26: batchVersion("2.6", qsTr("LATEST LONG VIDEO EDITING"))
    readonly property var batch25: batchVersion("2.5", qsTr("PREVIOUS-GENERATION LONG VIDEO EDITING (LUCY 2.5)"))
    readonly property var batch21: batchVersion("2.1", qsTr("PREVIOUS-GENERATION LONG VIDEO EDITING"))
    readonly property var realtimeVersions: [realtime26, realtime25, realtime21]
    readonly property var batchVersions: [batch26, batch25, batch21]
    readonly property var pricing: [
        {
            mode: qsTr("REALTIME"),
            resolution: "720p",
            credits: 2,
            unit: qsTr("PER 1S")
        },
        {
            mode: qsTr("LUCY 2.6 (REALTIME) · FAST MODE, LUCY 2.5 (REALTIME) · FAST MODE"),
            resolution: "720p",
            credits: 4,
            unit: qsTr("PER 1S")
        },
        {
            mode: qsTr("BATCH"),
            resolution: "720p",
            credits: 4,
            unit: qsTr("PER 1S")
        }
    ]
    readonly property var registry: ({
        id: "lucy",
        family: "lucy",
        title: qsTr("LUCY"),
        description: qsTr("EDIT VIDEO WITH CONTROLLED, TARGETED PROMPTS"),
        realtimePageGroup: "lucy-edit-live",
        batchPageGroup: "lucy-edit-2",
        aboutHeadline: qsTr("LUCY"),
        aboutDescription: qsTr("LUCY ENABLES TARGETED VIDEO EDITS, MODIFYING SPECIFIC ELEMENTS WHILE PRESERVING THE REST. EDIT INFINITE LONG VIDEOS IN REALTIME, WITH ZERO LATENCY, AND SEE YOUR CHANGES AS YOU TYPE."),
        batchAboutDescription: qsTr("EDIT ENTIRE VIDEOS WITH TEXT PROMPTS AND OPTIONAL REFERENCE IMAGES. LUCY SUPPORTS VIDEOS UP TO 30 MINUTES, MAKING IT EASY TO EDIT FULL VIDEOS FROM START TO FINISH IN A SINGLE WORKFLOW."),
        realtimeDescription: qsTr("EDIT VIDEO IN REALTIME WITH CONTROLLED, TARGETED PROMPTS"),
        batchDescription: qsTr("LONG-FORM VIDEO EDITING"),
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
        pricingDescription: qsTr("VIDEO MODELS ARE CHARGED PER SECOND OF GENERATED VIDEO. FINAL COST DEPENDS ON VIDEO DURATION AND SELECTED RESOLUTION."),
        fastModeDescription: qsTr("FAST MODE GIVES REALTIME SESSIONS LOWER LATENCY AND HIGHER THROUGHPUT; OUTPUT QUALITY IS UNCHANGED.")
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
                ? qsTr("SPEED SELECTION: STANDARD OR HD; HD REPRESENTS FAST MODE.")
                : qsTr("SPEED SELECTION: STANDARD; FAST/HD IS UNAVAILABLE FOR THIS MODEL.")
    }

    function realtimeStreamDescription(modelId) {
        return modelId === "lucy-2.1"
                ? qsTr("NATIVE 1088X624 WEBRTC VIDEO STREAM AT 30 FRAMES PER SECOND.")
                : qsTr("NATIVE 1280X720 WEBRTC VIDEO STREAM AT 30 FRAMES PER SECOND.")
    }

    function sessionStartEndpoint(modelId, supportsFastMode) {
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
                parameter("tier", "enumeration", "body", false, tierDescription(supportsFastMode), "standard", supportsFastMode ? ["standard", "hd"] : ["standard"])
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
                parameter("stream", "videoStream", "media", true, realtimeStreamDescription(modelId))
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
                parameter("prompt", "string", "message", true, qsTr("EDIT DESCRIPTION FOR LIVE TRANSFORMATION."), "", [], 3500),
                parameter("enhance_prompt", "boolean", "message", false, qsTr("REQUESTS SERVER-SIDE PROMPT ENHANCEMENT."), "false")
            ]
        )
    }

    function referenceEndpoint() {
        return endpoint(
            qsTr("SET REFERENCE IMAGE"),
            qsTr("SETS OR CLEARS THE LIVE EDITING REFERENCE IMAGE."),
            "websocket",
            "message",
            root.realtimeStreamPath,
            "set_image",
            true,
            "",
            [
                parameter("image_data", "imageBase64", "message", false, qsTr("RAW BASE64 JPEG, PNG, OR WEBP DATA; NULL CLEARS THE REFERENCE."), "", [], 0, root.referenceImageMaximumBytes, true),
                parameter("enhance_prompt", "boolean", "message", false, qsTr("REQUESTS SERVER-SIDE PROMPT ENHANCEMENT."), "false"),
                parameter("prompt", "string", "message", false, qsTr("OPTIONAL PROMPT APPLIED WITH THE REFERENCE IMAGE."), "", [], 3500)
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

    function realtimeApi(modelId, supportsReferenceImages, supportsFastMode) {
        const endpoints = [sessionStartEndpoint(modelId, supportsFastMode), signalingEndpoint(modelId), promptEndpoint()]
        if (supportsReferenceImages)
            endpoints.push(referenceEndpoint())
        endpoints.push(sessionEndEndpoint())
        return {
            documentationKey: modelId + "|realtime",
            summary: qsTr("REALTIME OPERATIONS USE SESSION-START CREDENTIALS, THE DECART SDK STREAM ROUTE, AND THE BILLING TIER BOUND TO THE SESSION INTENT."),
            endpoints: endpoints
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
            title: qsTr("LUCY"),
            description: qsTr("EDIT VIDEO IN REALTIME WITH CONTROLLED, TARGETED PROMPTS"),
            versionLabel: number,
            dropdownLabel: qsTr("LUCY %1").arg(number),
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
            title: qsTr("LUCY"),
            description: qsTr("LONG-FORM VIDEO EDITING"),
            versionLabel: number,
            dropdownLabel: qsTr("LUCY %1").arg(number),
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
