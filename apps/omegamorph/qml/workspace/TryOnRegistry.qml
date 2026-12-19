import QtQuick

QtObject {
    id: root

    readonly property string batchUnavailableReason: qsTr("BATCH GENERATION IS UNAVAILABLE UNTIL THE RUST BACKEND EXPOSES A SUPPORTED JOB CONTRACT.")
    readonly property string realtimeStreamPath: "/api/v1/realtime/v1/stream"
    readonly property int referenceImageMaximumBytes: 6 * 1024 * 1024
    readonly property var realtime36: realtimeVersion("3.6", qsTr("LATEST VIRTUAL TRY-ON"))
    readonly property var realtime35: realtimeVersion("3.5", qsTr("PREVIOUS-GENERATION VIRTUAL TRY-ON"))
    readonly property var batch36: batchVersion("3.6", qsTr("LATEST VIRTUAL TRY-ON"))
    readonly property var batch35: batchVersion("3.5", qsTr("PREVIOUS-GENERATION VIRTUAL TRY-ON"))
    readonly property var realtimeVersions: [realtime36, realtime35]
    readonly property var batchVersions: [batch36, batch35]
    readonly property var pricing: [
        {
            mode: qsTr("REALTIME"),
            resolution: "720p",
            credits: 2,
            unit: qsTr("PER 1S")
        },
        {
            mode: qsTr("REALTIME · FAST MODE"),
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
        id: "lucy-vton",
        family: "lucy-vton",
        title: qsTr("LUCY VIRTUAL TRY-ON"),
        description: qsTr("DRESS SUBJECTS WITH A PROMPT OR A GARMENT REFERENCE IMAGE"),
        realtimePageGroup: "lucy-vton-realtime",
        batchPageGroup: "lucy-vton",
        aboutHeadline: qsTr("LUCY VIRTUAL TRY-ON"),
        aboutDescription: qsTr("SWAP OUTFITS, ACCESSORIES, AND GARMENTS ON A LIVE VIDEO STREAM. UPLOAD A REFERENCE IMAGE OF THE GARMENT, DESCRIBE IT WITH A PROMPT, OR DO BOTH — LUCY VIRTUAL TRY-ON DRESSES THE SUBJECT AS THEY MOVE, HOLDING THE FIT, DRAPE, AND BODY SHAPE STABLE FRAME TO FRAME WITH ZERO PERCEPTIBLE LATENCY."),
        batchAboutDescription: qsTr("APPLY GARMENTS TO A FULL-LENGTH VIDEO IN ONE SHOT. UPLOAD A VIDEO OF A PERSON ALONG WITH A REFERENCE IMAGE OF THE OUTFIT — OR DESCRIBE IT WITH A PROMPT — AND LUCY VIRTUAL TRY-ON DRESSES THE SUBJECT REALISTICALLY, PRESERVING MOTION, BODY SHAPE, AND THE SURROUNDING SCENE FROM THE ORIGINAL CLIP."),
        realtimeDescription: qsTr("DRESS SUBJECTS LIVE WITH A PROMPT OR A GARMENT REFERENCE IMAGE"),
        batchDescription: qsTr("DRESS SUBJECTS IN LONG-FORM VIDEO USING A PROMPT OR A GARMENT REFERENCE IMAGE"),
        defaultVersion: "lucy-vton-3.6",
        defaultRealtimeVersion: "lucy-vton-3.6",
        defaultBatchVersion: "lucy-vton-3.6",
        promptRequired: false,
        promptOrReferenceRequired: true,
        referenceRequired: false,
        promptRequirement: qsTr("A PROMPT OR GARMENT REFERENCE IMAGE IS REQUIRED."),
        garmentReferenceName: qsTr("GARMENT REFERENCE"),
        promptPlaceholder: qsTr("DESCRIBE THE CLOTHING OR ACCESSORY TO TRY ON…"),
        heroVideo: "qrc:/homepage/models/lucy-vton.webm",
        preview: "qrc:/homepage/models/lucy-vton.webm",
        poster: "qrc:/homepage/models/lucy-vton.webp",
        icon: "qrc:/icons/models/v2/lucy-vton-live.svg",
        hoverIcon: "qrc:/icons/models/v2/lucy-vton-live-hover.svg",
        iconHover: "qrc:/icons/models/v2/lucy-vton-live-hover.svg",
        realtimeExamples: [
            "qrc:/models/realtime/lucy-vton/01-model.mp4",
            "qrc:/models/realtime/lucy-vton/02-lecturer.mp4",
            "qrc:/models/realtime/lucy-vton/03-home.mp4"
        ],
        aboutClips: [
            "qrc:/models/about/lucy-vton/01.mp4",
            "qrc:/models/about/lucy-vton/03.mp4"
        ],
        media: {
            preview: "qrc:/homepage/models/lucy-vton.webm",
            poster: "qrc:/homepage/models/lucy-vton.webp",
            icon: "qrc:/icons/models/v2/lucy-vton-live.svg",
            hoverIcon: "qrc:/icons/models/v2/lucy-vton-live-hover.svg",
            realtimeExamples: [
                "qrc:/models/realtime/lucy-vton/01-model.mp4",
                "qrc:/models/realtime/lucy-vton/02-lecturer.mp4",
                "qrc:/models/realtime/lucy-vton/03-home.mp4"
            ],
            aboutClips: [
                "qrc:/models/about/lucy-vton/01.mp4",
                "qrc:/models/about/lucy-vton/03.mp4"
            ]
        },
        versions: [realtime36, realtime35, batch36, batch35],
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
                parameter("tier", "enumeration", "body", false, qsTr("SPEED SELECTION: STANDARD OR HD; HD REPRESENTS FAST MODE."), "standard", ["standard", "hd"])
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
                parameter("stream", "videoStream", "media", true, qsTr("NATIVE 1280X720 WEBRTC VIDEO STREAM AT 30 FRAMES PER SECOND."))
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
                parameter("prompt", "string", "message", false, qsTr("DESCRIBE THE CLOTHING OR ACCESSORY TO TRY ON."), "", [], 3500),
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
                parameter("image_data", "imageBase64", "message", false, qsTr("RAW BASE64 JPEG, PNG, OR WEBP GARMENT REFERENCE; NULL CLEARS THE IMAGE."), "", [], 0, root.referenceImageMaximumBytes, true),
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

    function realtimeApi(modelId) {
        return {
            documentationKey: modelId + "|realtime",
            summary: qsTr("REALTIME OPERATIONS USE SESSION-START CREDENTIALS, THE DECART SDK STREAM ROUTE, AND THE BILLING TIER BOUND TO THE SESSION INTENT."),
            endpoints: [sessionStartEndpoint(modelId), signalingEndpoint(modelId), promptEndpoint(), referenceEndpoint(), sessionEndEndpoint()]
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

    function realtimeVersion(number, dropdownDescription) {
        const modelId = "lucy-vton-" + number
        return {
            id: modelId,
            key: modelId + "|realtime",
            family: "lucy-vton",
            surface: "realtime",
            pageGroup: "lucy-vton-realtime",
            title: qsTr("LUCY VIRTUAL TRY-ON"),
            description: qsTr("DRESS SUBJECTS LIVE WITH A PROMPT OR A GARMENT REFERENCE IMAGE"),
            versionLabel: qsTr("VIRTUAL TRY-ON %1").arg(number),
            dropdownLabel: qsTr("LUCY VIRTUAL TRY-ON %1").arg(number),
            dropdownDescription: dropdownDescription,
            generationKind: "stream",
            output: "video",
            creditRates: [creditRate(2, 4)],
            supportsReferenceImages: true,
            supportsFastMode: true,
            supportsEnhancePrompt: true,
            promptRequired: false,
            promptOrReferenceRequired: true,
            generationSupported: true,
            generationDisabledReason: "",
            maximumPromptCharacters: 3500,
            api: realtimeApi(modelId)
        }
    }

    function batchVersion(number, dropdownDescription) {
        const modelId = "lucy-vton-" + number
        return {
            id: modelId,
            key: modelId + "|batch",
            family: "lucy-vton",
            surface: "batch",
            pageGroup: "lucy-vton",
            title: qsTr("LUCY VIRTUAL TRY-ON"),
            description: qsTr("DRESS SUBJECTS IN LONG-FORM VIDEO USING A PROMPT OR A GARMENT REFERENCE IMAGE"),
            versionLabel: qsTr("VIRTUAL TRY-ON %1").arg(number),
            dropdownLabel: qsTr("LUCY VIRTUAL TRY-ON %1").arg(number),
            dropdownDescription: dropdownDescription,
            generationKind: "queue",
            output: "video",
            creditRates: [creditRate(4, null)],
            supportsReferenceImages: true,
            supportsFastMode: false,
            supportsEnhancePrompt: true,
            promptRequired: false,
            promptOrReferenceRequired: true,
            generationSupported: false,
            generationDisabledReason: root.batchUnavailableReason,
            maximumPromptCharacters: 3500,
            api: batchApi(modelId)
        }
    }
}
