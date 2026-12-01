import QtQuick

QtObject {
    id: root

    readonly property string batchUnavailableReason: qsTr("Batch generation is unavailable until the Rust backend exposes a supported job contract.")
    readonly property string realtimeStreamPath: "/api/v1/realtime/v1/stream"
    readonly property int referenceImageMaximumBytes: 6 * 1024 * 1024
    readonly property var realtime36: realtimeVersion("3.6", qsTr("Latest virtual try-on"))
    readonly property var realtime35: realtimeVersion("3.5", qsTr("Previous-generation virtual try-on"))
    readonly property var batch36: batchVersion("3.6", qsTr("Latest virtual try-on"))
    readonly property var batch35: batchVersion("3.5", qsTr("Previous-generation virtual try-on"))
    readonly property var realtimeVersions: [realtime36, realtime35]
    readonly property var batchVersions: [batch36, batch35]
    readonly property var pricing: [
        {
            mode: qsTr("Realtime"),
            resolution: "720p",
            credits: 2,
            unit: qsTr("per 1s")
        },
        {
            mode: qsTr("Lucy Virtual Try-On 3.6 (Realtime) · Fast mode, Lucy Virtual Try-On 3.5 (Realtime) · Fast mode"),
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
        id: "lucy-vton",
        family: "lucy-vton",
        title: qsTr("Lucy Virtual Try-On"),
        description: qsTr("Dress subjects with a prompt or a garment reference image"),
        realtimePageGroup: "lucy-vton-realtime",
        batchPageGroup: "lucy-vton",
        aboutHeadline: qsTr("Lucy Virtual Try-On"),
        aboutDescription: qsTr("Swap outfits, accessories, and garments on a live video stream. Upload a reference image of the garment, describe it with a prompt, or do both — Lucy Virtual Try-On dresses the subject as they move, holding the fit, drape, and body shape stable frame to frame with zero perceptible latency."),
        batchAboutDescription: qsTr("Apply garments to a full-length video in one shot. Upload a video of a person along with a reference image of the outfit — or describe it with a prompt — and Lucy Virtual Try-On dresses the subject realistically, preserving motion, body shape, and the surrounding scene from the original clip."),
        realtimeDescription: qsTr("Dress subjects live with a prompt or a garment reference image"),
        batchDescription: qsTr("Dress subjects in long-form video using a prompt or a garment reference image"),
        defaultVersion: "lucy-vton-3.6",
        defaultRealtimeVersion: "lucy-vton-3.6",
        defaultBatchVersion: "lucy-vton-3.6",
        promptRequired: false,
        promptOrReferenceRequired: true,
        referenceRequired: false,
        promptRequirement: qsTr("A prompt or garment reference image is required."),
        garmentReferenceName: qsTr("Garment reference"),
        promptPlaceholder: qsTr("Describe the clothing or accessory to try on…"),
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
                parameter("tier", "enumeration", "body", false, qsTr("Speed selection: standard or HD; HD represents fast mode."), "standard", ["standard", "hd"])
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
                parameter("stream", "videoStream", "media", true, qsTr("Native 1280x720 WebRTC video stream at 30 frames per second."))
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
                parameter("prompt", "string", "message", false, qsTr("Describe the clothing or accessory to try on."), "", [], 3500),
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
                parameter("image_data", "imageBase64", "message", false, qsTr("Raw base64 JPEG, PNG, or WebP garment reference; null clears the image."), "", [], 0, root.referenceImageMaximumBytes, true),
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

    function realtimeApi(modelId) {
        return {
            documentationKey: modelId + "|realtime",
            summary: qsTr("Realtime operations use session-start credentials, the Decart SDK stream route, and the billing tier bound to the session intent."),
            endpoints: [sessionStartEndpoint(modelId), signalingEndpoint(modelId), promptEndpoint(), referenceEndpoint(), sessionEndEndpoint()]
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

    function realtimeVersion(number, dropdownDescription) {
        const modelId = "lucy-vton-" + number
        return {
            id: modelId,
            key: modelId + "|realtime",
            family: "lucy-vton",
            surface: "realtime",
            pageGroup: "lucy-vton-realtime",
            title: qsTr("Lucy Virtual Try-On"),
            description: qsTr("Dress subjects live with a prompt or a garment reference image"),
            versionLabel: qsTr("Virtual Try-On %1").arg(number),
            dropdownLabel: qsTr("Lucy Virtual Try-On %1").arg(number),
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
            title: qsTr("Lucy Virtual Try-On"),
            description: qsTr("Dress subjects in long-form video using a prompt or a garment reference image"),
            versionLabel: qsTr("Virtual Try-On %1").arg(number),
            dropdownLabel: qsTr("Lucy Virtual Try-On %1").arg(number),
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
