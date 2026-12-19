#include "ModelRegistry.h"

#include <QSet>

#include <algorithm>
#include <array>
#include <cmath>
#include <utility>

namespace {

struct BillingRates
{
    bool applied = false;
    double creditsPerSecond = 0.0;
    double hdMultiplier = 1.0;
};

BillingRates &billingRates()
{
    static BillingRates rates;
    return rates;
}

ModelParameter parameter(QString name, ModelParameterType type, ModelParameterLocation location,
                         bool required, QString description, QString defaultValue = {},
                         QStringList options = {}, int maximumLength = 0,
                         qint64 maximumBytes = 0, bool nullable = false)
{
    return {std::move(name), type, location, required, nullable, std::move(description),
            std::move(defaultValue), std::move(options), maximumLength, maximumBytes};
}

bool supportsFastMode(const ModelVersion &version)
{
    return ModelRegistry::creditsPerSecond(version, ModelSpeed::Fast).has_value();
}

QString tierDescription(bool fastMode)
{
    return fastMode
        ? QStringLiteral("SPEED SELECTION: STANDARD OR HD; HD REPRESENTS FAST MODE.")
        : QStringLiteral("SPEED SELECTION: STANDARD; FAST/HD IS UNAVAILABLE FOR THIS MODEL.");
}

QString realtimeStreamDescription(const ModelVersion &version)
{
    if (version.id == QStringLiteral("lucy-2.1"))
        return QStringLiteral("NATIVE 1088X624 WEBRTC VIDEO STREAM AT 30 FRAMES PER SECOND.");
    if (version.family == ModelFamily::Restyle)
        return QStringLiteral("NATIVE 1280X704 WEBRTC VIDEO STREAM AT 30 FRAMES PER SECOND.");
    return QStringLiteral("NATIVE 1280X720 WEBRTC VIDEO STREAM AT 30 FRAMES PER SECOND.");
}

ModelEndpoint sessionStartEndpoint(const ModelVersion &version)
{
    const QString &modelId = version.id;
    const bool fastMode = supportsFastMode(version);
    return {
        QStringLiteral("DECLARE REALTIME SESSION"),
        QStringLiteral("CREATES A BOUNDED REALTIME SESSION INTENT THROUGH THE CONFIGURED RUST PROXY."),
        ModelEndpointTransport::Http,
        ModelEndpointMethod::Post,
        QStringLiteral("/api/v1/streaming/session-start"),
        {},
        true,
        {},
        {
            parameter(QStringLiteral("model"), ModelParameterType::Identifier,
                      ModelParameterLocation::Body, true,
                      QStringLiteral("REGISTRY MODEL IDENTIFIER."), modelId, {modelId}),
            parameter(QStringLiteral("character_id"), ModelParameterType::Identifier,
                      ModelParameterLocation::Body, false,
                      QStringLiteral("OPTIONAL SYNCHRONIZED CHARACTER IDENTIFIER."), {}, {}, 64),
            parameter(QStringLiteral("tier"), ModelParameterType::Enumeration,
                      ModelParameterLocation::Body, false,
                      tierDescription(fastMode),
                      QStringLiteral("standard"),
                      fastMode ? QStringList{QStringLiteral("standard"), QStringLiteral("hd")}
                               : QStringList{QStringLiteral("standard")})
        }
    };
}

ModelEndpoint signalingEndpoint(const ModelVersion &version)
{
    const QString &modelId = version.id;
    return {
        QStringLiteral("OPEN REALTIME SIGNALING"),
        QStringLiteral("OPENS DECART SDK SIGNALING BY APPENDING /V1/STREAM TO THE SESSION-START REALTIME_BASE_URL; LIVEKIT CARRIES MEDIA."),
        ModelEndpointTransport::WebSocket,
        ModelEndpointMethod::Connect,
        QStringLiteral("/api/v1/realtime/v1/stream"),
        {},
        true,
        {},
        {
            parameter(QStringLiteral("api_key"), ModelParameterType::Identifier,
                      ModelParameterLocation::Query, true,
                      QStringLiteral("SINGLE-USE CREDENTIAL RETURNED BY SESSION-START; NEVER THE USER ACCESS TOKEN.")),
            parameter(QStringLiteral("model"), ModelParameterType::Identifier,
                      ModelParameterLocation::Query, true,
                      QStringLiteral("CANONICAL REGISTRY MODEL IDENTIFIER SELECTED FOR THE SESSION INTENT."), modelId, {modelId}),
            parameter(QStringLiteral("user_agent"), ModelParameterType::String,
                      ModelParameterLocation::Query, true,
                      QStringLiteral("INTEGRATION USER AGENT APPENDED BY THE DECART SDK.")),
            parameter(QStringLiteral("stream"), ModelParameterType::VideoStream,
                      ModelParameterLocation::Media, true,
                      realtimeStreamDescription(version))
        }
    };
}

ModelEndpoint promptEndpoint(const QString &promptDescription, bool promptRequired)
{
    return {
        QStringLiteral("SUBMIT PROMPT"),
        QStringLiteral("UPDATES THE LIVE EDIT PROMPT AFTER SIGNALING IS CONNECTED."),
        ModelEndpointTransport::WebSocket,
        ModelEndpointMethod::Message,
        QStringLiteral("/api/v1/realtime/v1/stream"),
        QStringLiteral("prompt"),
        true,
        {},
        {
            parameter(QStringLiteral("prompt"), ModelParameterType::String,
                      ModelParameterLocation::Message, promptRequired,
                      promptDescription, {}, {}, 3500),
            parameter(QStringLiteral("enhance_prompt"), ModelParameterType::Boolean,
                      ModelParameterLocation::Message, false,
                      QStringLiteral("REQUESTS SERVER-SIDE PROMPT ENHANCEMENT."),
                      QStringLiteral("false"))
        }
    };
}

ModelEndpoint referenceEndpoint(const QString &imageDescription)
{
    return {
        QStringLiteral("SET REFERENCE IMAGE"),
        QStringLiteral("SETS OR CLEARS THE LIVE EDITING REFERENCE IMAGE."),
        ModelEndpointTransport::WebSocket,
        ModelEndpointMethod::Message,
        QStringLiteral("/api/v1/realtime/v1/stream"),
        QStringLiteral("set_image"),
        true,
        {},
        {
            parameter(QStringLiteral("image_data"), ModelParameterType::ImageBase64,
                      ModelParameterLocation::Message, false,
                      imageDescription, {}, {}, 0, 6LL * 1024LL * 1024LL, true),
            parameter(QStringLiteral("enhance_prompt"), ModelParameterType::Boolean,
                      ModelParameterLocation::Message, false,
                      QStringLiteral("REQUESTS SERVER-SIDE PROMPT ENHANCEMENT."),
                      QStringLiteral("false")),
            parameter(QStringLiteral("prompt"), ModelParameterType::String,
                      ModelParameterLocation::Message, false,
                      QStringLiteral("OPTIONAL PROMPT APPLIED WITH THE REFERENCE IMAGE."), {}, {}, 3500)
        }
    };
}

ModelEndpoint sessionEndEndpoint()
{
    return {
        QStringLiteral("END REALTIME SESSION"),
        QStringLiteral("PERFORMS IDEMPOTENT REALTIME SESSION CLEANUP THROUGH THE CONFIGURED RUST PROXY."),
        ModelEndpointTransport::Http,
        ModelEndpointMethod::Post,
        QStringLiteral("/api/v1/streaming/end"),
        {},
        true,
        {},
        {
            parameter(QStringLiteral("session_id"), ModelParameterType::Identifier,
                      ModelParameterLocation::Body, true,
                      QStringLiteral("REALTIME SESSION INTENT IDENTIFIER.")),
            parameter(QStringLiteral("reason"), ModelParameterType::String,
                      ModelParameterLocation::Body, false,
                      QStringLiteral("OPTIONAL BOUNDED LOCAL DISCONNECT REASON."), {}, {}, 128)
        }
    };
}

ModelApiDocumentation realtimeApi(const ModelVersion &version)
{
    const bool tryOn = version.family == ModelFamily::TryOn;
    const QString promptDescription = tryOn
                                          ? QStringLiteral("DESCRIBE THE CLOTHING OR ACCESSORY TO TRY ON.")
                                          : version.family == ModelFamily::Restyle
                                                ? QStringLiteral("STYLE TRANSFORMATION DESCRIPTION")
                                                : QStringLiteral("EDIT DESCRIPTION FOR LIVE TRANSFORMATION.");
    QVector<ModelEndpoint> endpoints{
        sessionStartEndpoint(version),
        signalingEndpoint(version),
        promptEndpoint(promptDescription, !tryOn)
    };
    if (version.supportsReferenceImages) {
        const QString imageDescription = tryOn
                                             ? QStringLiteral("RAW BASE64 JPEG, PNG, OR WEBP GARMENT REFERENCE; NULL CLEARS THE IMAGE.")
                                             : QStringLiteral("RAW BASE64 JPEG, PNG, OR WEBP DATA; NULL CLEARS THE REFERENCE.");
        endpoints.append(referenceEndpoint(imageDescription));
    }
    endpoints.append(sessionEndEndpoint());
    return {
        version.id + QStringLiteral("|realtime"),
        QStringLiteral("REALTIME OPERATIONS USE SESSION-START CREDENTIALS, THE DECART SDK STREAM ROUTE, AND THE BILLING TIER BOUND TO THE SESSION INTENT."),
        std::move(endpoints)
    };
}

ModelApiDocumentation batchApi(const QString &modelId)
{
    const QString reason = QStringLiteral("BATCH GENERATION IS UNAVAILABLE UNTIL THE RUST BACKEND EXPOSES A SUPPORTED JOB CONTRACT.");
    return {
        modelId + QStringLiteral("|batch"),
        reason,
        {{
            QStringLiteral("SUBMIT BATCH GENERATION"),
            reason,
            ModelEndpointTransport::Unavailable,
            ModelEndpointMethod::None,
            {},
            {},
            false,
            reason,
            {}
        }}
    };
}

ModelVersion completeVersion(ModelVersion version, int standardCredits,
                             std::optional<int> fastCredits)
{
    version.key = version.id + QLatin1Char('|') + QString(ModelRegistry::surfaceName(version.surface));
    version.generationKind = version.surface == ModelSurface::Realtime
                                 ? ModelGenerationKind::Stream
                                 : ModelGenerationKind::Queue;
    version.output = ModelOutput::Video;
    version.creditRates = {{ModelResolution::Hd720, standardCredits, fastCredits}};
    version.generationSupported = version.surface == ModelSurface::Realtime;
    if (version.surface == ModelSurface::Batch) {
        version.generationDisabledReason = QStringLiteral("BATCH GENERATION IS UNAVAILABLE UNTIL THE RUST BACKEND EXPOSES A SUPPORTED JOB CONTRACT.");
        version.api = batchApi(version.id);
    } else {
        version.api = realtimeApi(version);
    }
    return version;
}

const std::array<ModelFamilyDefinition, 3> &familyData()
{
    static const std::array<ModelFamilyDefinition, 3> data{{
        {
            ModelFamily::Lucy,
            QStringLiteral("lucy"),
            QStringLiteral("LUCY"),
            QStringLiteral("EDIT VIDEO WITH CONTROLLED, TARGETED PROMPTS"),
            QStringLiteral("lucy-edit-live"),
            QStringLiteral("lucy-edit-2"),
            QStringLiteral("LUCY"),
            QStringLiteral("LUCY ENABLES TARGETED VIDEO EDITS, MODIFYING SPECIFIC ELEMENTS WHILE PRESERVING THE REST. EDIT INFINITE LONG VIDEOS IN REALTIME, WITH ZERO LATENCY, AND SEE YOUR CHANGES AS YOU TYPE."),
            QStringLiteral("EDIT ENTIRE VIDEOS WITH TEXT PROMPTS AND OPTIONAL REFERENCE IMAGES. LUCY SUPPORTS VIDEOS UP TO 30 MINUTES, MAKING IT EASY TO EDIT FULL VIDEOS FROM START TO FINISH IN A SINGLE WORKFLOW."),
            {
                QStringLiteral("qrc:/homepage/models/lucy-edit.webm"),
                QStringLiteral("qrc:/homepage/models/lucy-edit.webp"),
                QStringLiteral("qrc:/icons/models/v2/lucy-edit-live.svg"),
                QStringLiteral("qrc:/icons/models/v2/lucy-edit-live-hover.svg"),
                {
                    QStringLiteral("qrc:/models/realtime/lucy/01-warm-white-wall.mp4"),
                    QStringLiteral("qrc:/models/realtime/lucy/02-window-shadow.mp4"),
                    QStringLiteral("qrc:/models/realtime/lucy/03-bare-desk.mp4")
                },
                {
                    QStringLiteral("qrc:/models/about/lucy/01.mp4"),
                    QStringLiteral("qrc:/models/about/lucy/02.mp4"),
                    QStringLiteral("qrc:/models/about/lucy/03.mp4")
                }
            }
        },
        {
            ModelFamily::Restyle,
            QStringLiteral("lucy-restyle"),
            QStringLiteral("LUCY RESTYLE"),
            QStringLiteral("RESTYLE VIDEO WITH TEXT PROMPTS"),
            QStringLiteral("lucy-restyle-live"),
            QStringLiteral("lucy-restyle-v2v"),
            QStringLiteral("LUCY RESTYLE"),
            QStringLiteral("LUCY RESTYLE IS A ZERO-LATENCY, AUTOREGRESSIVE VIDEO MODEL - GENERATING VIDEO INFINITELY AND IN REAL TIME. IT ALLOWS RESTYLING OF ANY VIDEO, INSTANTLY ADAPTS TO INPUT AND KEEPS TEMPORAL COHERENCE."),
            QStringLiteral("APPLY A NEW VISUAL STYLE TO ENTIRE VIDEOS - NOT JUST SHORT SCENES. LSD LONG-FORM SUPPORTS VIDEOS OF ANY LENGTH UP TO 30 MINUTES, MAKING IT EASY TO RESTYLE FULL VIDEOS FROM START TO FINISH IN A SINGLE WORKFLOW."),
            {
                QStringLiteral("qrc:/homepage/models/lucy-restyle.webm"),
                QStringLiteral("qrc:/homepage/models/lucy-restyle.webp"),
                QStringLiteral("qrc:/icons/models/v2/lucy-restyle-live.svg"),
                QStringLiteral("qrc:/icons/models/v2/lucy-restyle-live-hover.svg"),
                {
                    QStringLiteral("qrc:/models/realtime/lucy-restyle/01-podcast-mic.mp4"),
                    QStringLiteral("qrc:/models/realtime/lucy-restyle/02-home-office-webcam.mp4"),
                    QStringLiteral("qrc:/models/realtime/lucy-restyle/03-founder-pitch.mp4")
                },
                {
                    QStringLiteral("qrc:/models/about/lucy-restyle/01.mp4"),
                    QStringLiteral("qrc:/models/about/lucy-restyle/02.mp4"),
                    QStringLiteral("qrc:/models/about/lucy-restyle/03.mp4")
                }
            }
        },
        {
            ModelFamily::TryOn,
            QStringLiteral("lucy-vton"),
            QStringLiteral("LUCY VIRTUAL TRY-ON"),
            QStringLiteral("DRESS SUBJECTS WITH A PROMPT OR A GARMENT REFERENCE IMAGE"),
            QStringLiteral("lucy-vton-realtime"),
            QStringLiteral("lucy-vton"),
            QStringLiteral("LUCY VIRTUAL TRY-ON"),
            QStringLiteral("SWAP OUTFITS, ACCESSORIES, AND GARMENTS ON A LIVE VIDEO STREAM. UPLOAD A REFERENCE IMAGE OF THE GARMENT, DESCRIBE IT WITH A PROMPT, OR DO BOTH — LUCY VIRTUAL TRY-ON DRESSES THE SUBJECT AS THEY MOVE, HOLDING THE FIT, DRAPE, AND BODY SHAPE STABLE FRAME TO FRAME WITH ZERO PERCEPTIBLE LATENCY."),
            QStringLiteral("APPLY GARMENTS TO A FULL-LENGTH VIDEO IN ONE SHOT. UPLOAD A VIDEO OF A PERSON ALONG WITH A REFERENCE IMAGE OF THE OUTFIT — OR DESCRIBE IT WITH A PROMPT — AND LUCY VIRTUAL TRY-ON DRESSES THE SUBJECT REALISTICALLY, PRESERVING MOTION, BODY SHAPE, AND THE SURROUNDING SCENE FROM THE ORIGINAL CLIP."),
            {
                QStringLiteral("qrc:/homepage/models/lucy-vton.webm"),
                QStringLiteral("qrc:/homepage/models/lucy-vton.webp"),
                QStringLiteral("qrc:/icons/models/v2/lucy-vton-live.svg"),
                QStringLiteral("qrc:/icons/models/v2/lucy-vton-live-hover.svg"),
                {
                    QStringLiteral("qrc:/models/realtime/lucy-vton/01-model.mp4"),
                    QStringLiteral("qrc:/models/realtime/lucy-vton/02-lecturer.mp4"),
                    QStringLiteral("qrc:/models/realtime/lucy-vton/03-home.mp4")
                },
                {
                    QStringLiteral("qrc:/models/about/lucy-vton/01.mp4"),
                    QStringLiteral("qrc:/models/about/lucy-vton/03.mp4")
                }
            }
        }
    }};
    return data;
}

ModelVersion lucyVersion(const QString &id, ModelSurface surface, const QString &versionLabel,
                         const QString &dropdownDescription, int standardCredits,
                         std::optional<int> fastCredits, bool referenceImages = false)
{
    ModelVersion version;
    version.id = id;
    version.family = ModelFamily::Lucy;
    version.surface = surface;
    version.pageGroup = surface == ModelSurface::Realtime
                            ? QStringLiteral("lucy-edit-live")
                            : QStringLiteral("lucy-edit-2");
    version.title = QStringLiteral("LUCY");
    version.description = surface == ModelSurface::Realtime
                              ? QStringLiteral("EDIT VIDEO IN REALTIME WITH CONTROLLED, TARGETED PROMPTS")
                              : QStringLiteral("LONG-FORM VIDEO EDITING");
    version.versionLabel = versionLabel;
    version.dropdownLabel = QStringLiteral("LUCY ") + versionLabel;
    version.dropdownDescription = dropdownDescription;
    version.supportsReferenceImages = referenceImages || surface == ModelSurface::Batch;
    return completeVersion(std::move(version), standardCredits, fastCredits);
}

ModelVersion restyleVersion(ModelSurface surface)
{
    ModelVersion version;
    version.id = QStringLiteral("lucy-restyle-2");
    version.family = ModelFamily::Restyle;
    version.surface = surface;
    version.pageGroup = surface == ModelSurface::Realtime
                            ? QStringLiteral("lucy-restyle-live")
                            : QStringLiteral("lucy-restyle-v2v");
    version.title = QStringLiteral("LUCY RESTYLE");
    version.description = surface == ModelSurface::Realtime
                              ? QStringLiteral("RESTYLE VIDEO IN REALTIME")
                              : QStringLiteral("LONG-FORM VIDEO RESTYLING");
    version.dropdownLabel = version.title;
    version.dropdownDescription = version.description;
    return completeVersion(std::move(version), 1, std::nullopt);
}

ModelVersion tryOnVersion(const QString &number, ModelSurface surface)
{
    ModelVersion version;
    version.id = QStringLiteral("lucy-vton-") + number;
    version.family = ModelFamily::TryOn;
    version.surface = surface;
    version.pageGroup = surface == ModelSurface::Realtime
                            ? QStringLiteral("lucy-vton-realtime")
                            : QStringLiteral("lucy-vton");
    version.title = QStringLiteral("LUCY VIRTUAL TRY-ON");
    version.description = surface == ModelSurface::Realtime
                              ? QStringLiteral("DRESS SUBJECTS LIVE WITH A PROMPT OR A GARMENT REFERENCE IMAGE")
                              : QStringLiteral("DRESS SUBJECTS IN LONG-FORM VIDEO USING A PROMPT OR A GARMENT REFERENCE IMAGE");
    version.versionLabel = QStringLiteral("VIRTUAL TRY-ON ") + number;
    version.dropdownLabel = QStringLiteral("LUCY VIRTUAL TRY-ON ") + number;
    version.dropdownDescription = number == QStringLiteral("3.6")
                                      ? QStringLiteral("LATEST VIRTUAL TRY-ON")
                                      : QStringLiteral("PREVIOUS-GENERATION VIRTUAL TRY-ON");
    version.supportsReferenceImages = true;
    return completeVersion(std::move(version), surface == ModelSurface::Realtime ? 2 : 4,
                           surface == ModelSurface::Realtime ? std::optional<int>{4} : std::nullopt);
}

const std::array<ModelVersion, 12> &versionData()
{
    static const std::array<ModelVersion, 12> data{
        lucyVersion(QStringLiteral("lucy-2.6"), ModelSurface::Realtime, QStringLiteral("2.6"),
                    QStringLiteral("LATEST QUALITY WITH REFERENCE IMAGE SUPPORT"), 2, 4, true),
        lucyVersion(QStringLiteral("lucy-2.5"), ModelSurface::Realtime, QStringLiteral("2.5"),
                    QStringLiteral("PREVIOUS-GENERATION QUALITY WITH REFERENCE IMAGE SUPPORT"), 2, 4, true),
        lucyVersion(QStringLiteral("lucy-2.1"), ModelSurface::Realtime, QStringLiteral("2.1"),
                    QStringLiteral("PREVIOUS-GENERATION VIDEO EDITING"), 2, std::nullopt),
        lucyVersion(QStringLiteral("lucy-2.6"), ModelSurface::Batch, QStringLiteral("2.6"),
                    QStringLiteral("LATEST LONG VIDEO EDITING"), 4, std::nullopt),
        lucyVersion(QStringLiteral("lucy-2.5"), ModelSurface::Batch, QStringLiteral("2.5"),
                    QStringLiteral("PREVIOUS-GENERATION LONG VIDEO EDITING (LUCY 2.5)"), 4, std::nullopt),
        lucyVersion(QStringLiteral("lucy-2.1"), ModelSurface::Batch, QStringLiteral("2.1"),
                    QStringLiteral("PREVIOUS-GENERATION LONG VIDEO EDITING"), 4, std::nullopt),
        restyleVersion(ModelSurface::Realtime),
        restyleVersion(ModelSurface::Batch),
        tryOnVersion(QStringLiteral("3.6"), ModelSurface::Realtime),
        tryOnVersion(QStringLiteral("3.5"), ModelSurface::Realtime),
        tryOnVersion(QStringLiteral("3.6"), ModelSurface::Batch),
        tryOnVersion(QStringLiteral("3.5"), ModelSurface::Batch)
    };
    return data;
}

}

std::span<const ModelFamilyDefinition> ModelRegistry::families() noexcept
{
    return familyData();
}

std::span<const ModelVersion> ModelRegistry::versions() noexcept
{
    return versionData();
}

const ModelFamilyDefinition *ModelRegistry::family(ModelFamily value) noexcept
{
    const auto &items = familyData();
    const auto it = std::find_if(items.begin(), items.end(), [value](const auto &item) {
        return item.family == value;
    });
    return it == items.end() ? nullptr : &*it;
}

const ModelFamilyDefinition *ModelRegistry::family(QStringView familyId) noexcept
{
    const auto &items = familyData();
    const auto it = std::find_if(items.begin(), items.end(), [familyId](const auto &item) {
        return item.id.compare(familyId) == 0;
    });
    return it == items.end() ? nullptr : &*it;
}

const ModelFamilyDefinition *ModelRegistry::familyForModel(QStringView modelId)
{
    const QString id = normalizeModelId(modelId);
    const auto &items = versionData();
    const auto it = std::find_if(items.begin(), items.end(), [&id](const auto &item) {
        return item.id == id;
    });
    return it == items.end() ? nullptr : family(it->family);
}

const ModelVersion *ModelRegistry::version(QStringView modelId, ModelSurface surface)
{
    const QString id = normalizeModelId(modelId);
    const auto &items = versionData();
    const auto it = std::find_if(items.begin(), items.end(), [&id, surface](const auto &item) {
        return item.id == id && item.surface == surface;
    });
    return it == items.end() ? nullptr : &*it;
}

const ModelVersion *ModelRegistry::versionFromKey(QStringView key)
{
    const QString value = key.trimmed().toString();
    const qsizetype separator = value.lastIndexOf(QLatin1Char('|'));
    if (separator <= 0 || separator + 1 >= value.size())
        return nullptr;
    const auto parsedSurface = surfaceFromName(QStringView{value}.sliced(separator + 1));
    return parsedSurface ? version(QStringView{value}.first(separator), *parsedSurface) : nullptr;
}

QVector<const ModelVersion *> ModelRegistry::versionsFor(ModelFamily value,
                                                          std::optional<ModelSurface> surface)
{
    QVector<const ModelVersion *> result;
    for (const auto &item : versionData()) {
        if (item.family == value && (!surface || item.surface == *surface))
            result.append(&item);
    }
    return result;
}

const ModelVersion *ModelRegistry::defaultVersion(ModelFamily value, ModelSurface surface) noexcept
{
    const auto &items = versionData();
    const auto it = std::find_if(items.begin(), items.end(), [value, surface](const auto &item) {
        return item.family == value && item.surface == surface;
    });
    return it == items.end() ? nullptr : &*it;
}

QVector<ModelSurface> ModelRegistry::surfaces(ModelFamily value)
{
    QVector<ModelSurface> result;
    for (const ModelSurface surface : {ModelSurface::Realtime, ModelSurface::Batch}) {
        if (defaultVersion(value, surface))
            result.append(surface);
    }
    return result;
}

QString ModelRegistry::normalizeModelId(QStringView modelId)
{
    const QString id = modelId.trimmed().toString();
    return id == QStringLiteral("lucy-latest") ? QStringLiteral("lucy-2.6") : id;
}

bool ModelRegistry::isKnownModelId(QStringView modelId)
{
    const QString id = normalizeModelId(modelId);
    return std::any_of(versionData().begin(), versionData().end(), [&id](const auto &item) {
        return item.id == id;
    });
}

QStringView ModelRegistry::surfaceName(ModelSurface surface) noexcept
{
    switch (surface) {
    case ModelSurface::Realtime:
        return QStringView{u"realtime"};
    case ModelSurface::Batch:
        return QStringView{u"batch"};
    }
    return {};
}

QStringView ModelRegistry::generationKindName(ModelGenerationKind kind) noexcept
{
    switch (kind) {
    case ModelGenerationKind::Stream:
        return QStringView{u"stream"};
    case ModelGenerationKind::Queue:
        return QStringView{u"queue"};
    }
    return {};
}

QStringView ModelRegistry::outputName(ModelOutput output) noexcept
{
    switch (output) {
    case ModelOutput::Video:
        return QStringView{u"video"};
    }
    return {};
}

QStringView ModelRegistry::resolutionName(ModelResolution resolution) noexcept
{
    switch (resolution) {
    case ModelResolution::Hd720:
        return QStringView{u"720p"};
    }
    return {};
}

QStringView ModelRegistry::speedName(ModelSpeed speed) noexcept
{
    switch (speed) {
    case ModelSpeed::Standard:
        return QStringView{u"standard"};
    case ModelSpeed::Fast:
        return QStringView{u"fast"};
    }
    return {};
}

QStringView ModelRegistry::billingTierName(ModelSpeed speed) noexcept
{
    switch (speed) {
    case ModelSpeed::Standard:
        return QStringView{u"standard"};
    case ModelSpeed::Fast:
        return QStringView{u"hd"};
    }
    return {};
}

std::optional<ModelSurface> ModelRegistry::surfaceFromName(QStringView name) noexcept
{
    if (name == QStringView{u"realtime"})
        return ModelSurface::Realtime;
    if (name == QStringView{u"batch"})
        return ModelSurface::Batch;
    return std::nullopt;
}

std::optional<ModelSpeed> ModelRegistry::speedFromName(QStringView name) noexcept
{
    const QStringView value = name.trimmed();
    if (value == QStringView{u"standard"})
        return ModelSpeed::Standard;
    if (value == QStringView{u"fast"} || value == QStringView{u"hd"})
        return ModelSpeed::Fast;
    return std::nullopt;
}

QVector<ModelResolution> ModelRegistry::resolutions(const ModelVersion &version)
{
    QVector<ModelResolution> result;
    for (const auto &rate : version.creditRates) {
        if (!result.contains(rate.resolution))
            result.append(rate.resolution);
    }
    return result;
}

QVector<ModelSpeed> ModelRegistry::speeds(const ModelVersion &version, ModelResolution resolution)
{
    QVector<ModelSpeed> result;
    for (const auto &rate : version.creditRates) {
        if (rate.resolution != resolution)
            continue;
        result.append(ModelSpeed::Standard);
        if (rate.fastCreditsPerSecond)
            result.append(ModelSpeed::Fast);
        break;
    }
    return result;
}

void ModelRegistry::setBillingRates(double creditsPerSecond, double hdMultiplier)
{
    if (!std::isfinite(creditsPerSecond) || creditsPerSecond <= 0.0
        || !std::isfinite(hdMultiplier) || hdMultiplier <= 0.0)
        return;
    BillingRates &rates = billingRates();
    rates.applied = true;
    rates.creditsPerSecond = creditsPerSecond;
    rates.hdMultiplier = hdMultiplier;
}

std::optional<double> ModelRegistry::creditsPerSecond(const ModelVersion &version, ModelSpeed speed,
                                                      ModelResolution resolution) noexcept
{
    const BillingRates &rates = billingRates();
    for (const auto &rate : version.creditRates) {
        if (rate.resolution != resolution)
            continue;
        if (speed == ModelSpeed::Standard) {
            return rates.applied ? rates.creditsPerSecond
                                 : static_cast<double>(rate.standardCreditsPerSecond);
        }
        if (!rate.fastCreditsPerSecond)
            return std::nullopt;
        return rates.applied ? rates.creditsPerSecond * rates.hdMultiplier
                             : static_cast<double>(*rate.fastCreditsPerSecond);
    }
    return std::nullopt;
}

namespace {

const QStringList &fallbackAllowedModelIds()
{
    static const QStringList ids{
        QStringLiteral("lucy-2.1"),
        QStringLiteral("lucy-2.5"),
        QStringLiteral("lucy-2.6"),
        QStringLiteral("lucy-restyle-2")
    };
    return ids;
}

void appendNormalizedId(QStringList &ids, QStringView value)
{
    const QString id = ModelRegistry::normalizeModelId(value);
    if (!id.isEmpty() && ModelRegistry::isKnownModelId(id) && !ids.contains(id))
        ids.append(id);
}

ModelValidationResult validationError(ModelValidationError error, const QString &message)
{
    return {error, message};
}

}

QStringList ModelRegistry::allowedModelIds(const QVariantMap &bootstrap)
{
    const QVariant engineValue = bootstrap.value(QStringLiteral("decart"));
    if (engineValue.isValid() && !engineValue.isNull()
        && engineValue.typeId() != QMetaType::QVariantMap) {
        return {};
    }

    const QVariantMap engine = engineValue.toMap();
    const QVariant allowed = engine.value(QStringLiteral("allowed_models"));
    if (!allowed.isValid() || allowed.isNull())
        return fallbackAllowedModelIds();

    QStringList ids;
    if (allowed.typeId() == QMetaType::QString) {
        const QString value = allowed.toString().trimmed();
        if (value.isEmpty())
            return fallbackAllowedModelIds();
        const QStringList entries = value.split(QLatin1Char(','), Qt::SkipEmptyParts);
        for (const QString &entry : entries)
            appendNormalizedId(ids, QStringView{entry}.trimmed());
        return ids;
    }

    if (allowed.typeId() == QMetaType::QStringList) {
        const QStringList entries = allowed.toStringList();
        if (entries.isEmpty())
            return fallbackAllowedModelIds();
        for (const QString &entry : entries)
            appendNormalizedId(ids, QStringView{entry}.trimmed());
        return ids;
    }

    if (allowed.typeId() == QMetaType::QVariantList) {
        const QVariantList entries = allowed.toList();
        if (entries.isEmpty())
            return fallbackAllowedModelIds();
        for (const QVariant &entry : entries) {
            if (entry.typeId() == QMetaType::QString)
                appendNormalizedId(ids, QStringView{entry.toString()}.trimmed());
        }
        return ids;
    }

    return {};
}

QString ModelRegistry::defaultModelId(const QVariantMap &bootstrap)
{
    const QVariant engineValue = bootstrap.value(QStringLiteral("decart"));
    if (!engineValue.isValid() || engineValue.isNull()
        || engineValue.typeId() != QMetaType::QVariantMap) {
        return QStringLiteral("lucy-2.6");
    }
    const QString configured = engineValue.toMap().value(QStringLiteral("default_model")).toString();
    return configured.trimmed().isEmpty()
               ? QStringLiteral("lucy-2.6")
               : normalizeModelId(QStringView{configured}.trimmed());
}

QVector<const ModelVersion *> ModelRegistry::allowedVersions(const QVariantMap &bootstrap,
                                                              std::optional<ModelSurface> surface)
{
    return allowedVersions(allowedModelIds(bootstrap), surface);
}

QVector<const ModelVersion *> ModelRegistry::allowedVersions(const QStringList &allowedIds,
                                                              std::optional<ModelSurface> surface)
{
    QSet<QString> ids;
    for (const QString &allowedId : allowedIds) {
        const QString id = normalizeModelId(QStringView{allowedId}.trimmed());
        if (!id.isEmpty())
            ids.insert(id);
    }

    QVector<const ModelVersion *> result;
    for (const ModelVersion &candidate : versions()) {
        if (ids.contains(candidate.id) && (!surface || candidate.surface == *surface))
            result.append(&candidate);
    }
    return result;
}

bool ModelRegistry::isModelAllowed(QStringView modelId, const QVariantMap &bootstrap)
{
    const QString id = normalizeModelId(modelId);
    return isKnownModelId(id) && allowedModelIds(bootstrap).contains(id);
}

const ModelVersion *ModelRegistry::resolveDefaultVersion(const QVariantMap &bootstrap,
                                                          ModelSurface surface)
{
    const QString id = defaultModelId(bootstrap);
    return isModelAllowed(id, bootstrap) ? version(id, surface) : nullptr;
}

ModelValidationResult ModelRegistry::validateBootstrap(const QVariantMap &bootstrap)
{
    if (allowedVersions(bootstrap).isEmpty()) {
        return validationError(ModelValidationError::NoModelsAllowed,
                               QStringLiteral("BOOTSTRAP DOES NOT ALLOW ANY REGISTERED MODELS."));
    }

    const QString id = defaultModelId(bootstrap);
    if (!isKnownModelId(id)) {
        return validationError(ModelValidationError::DefaultModelUnknown,
                               QStringLiteral("BOOTSTRAP DEFAULT MODEL IS NOT REGISTERED."));
    }
    if (!isModelAllowed(id, bootstrap)) {
        return validationError(ModelValidationError::DefaultModelNotAllowed,
                               QStringLiteral("BOOTSTRAP DEFAULT MODEL IS NOT IN THE ALLOWED-MODEL SET."));
    }
    return {};
}

ModelValidationResult ModelRegistry::validateSelection(QStringView modelId, ModelSurface surface,
                                                        const QVariantMap &bootstrap)
{
    if (modelId.trimmed().isEmpty()) {
        return validationError(ModelValidationError::EmptyModelId,
                               QStringLiteral("MODEL IDENTIFIER IS REQUIRED."));
    }

    const QString id = normalizeModelId(modelId);
    if (id.size() > 64) {
        return validationError(ModelValidationError::UnknownModel,
                               QStringLiteral("MODEL IDENTIFIER MUST NOT EXCEED 64 CHARACTERS."));
    }
    if (!isKnownModelId(id)) {
        return validationError(ModelValidationError::UnknownModel,
                               QStringLiteral("MODEL IDENTIFIER IS NOT REGISTERED."));
    }

    const ModelVersion *selected = version(id, surface);
    if (!selected) {
        return validationError(ModelValidationError::SurfaceUnavailable,
                               QStringLiteral("THE REQUESTED SURFACE IS UNAVAILABLE FOR THIS MODEL."));
    }
    if (surface == ModelSurface::Realtime && !selected->generationSupported) {
        return validationError(ModelValidationError::SurfaceUnavailable,
                               QStringLiteral("THE REQUESTED SURFACE IS UNAVAILABLE FOR THIS MODEL."));
    }
    if (!isModelAllowed(id, bootstrap)) {
        return validationError(ModelValidationError::ModelNotAllowed,
                               QStringLiteral("MODEL IS NOT ALLOWED BY BOOTSTRAP CONFIGURATION."));
    }
    return {};
}

ModelValidationResult ModelRegistry::validateRealtimeSelection(QStringView modelId, ModelSpeed speed,
                                                                ModelResolution resolution,
                                                                const QVariantMap &bootstrap)
{
    const ModelValidationResult selection = validateSelection(modelId, ModelSurface::Realtime, bootstrap);
    if (!selection)
        return selection;

    const ModelVersion *selected = version(modelId, ModelSurface::Realtime);
    if (!selected || !selected->generationSupported) {
        return validationError(ModelValidationError::RealtimeRequired,
                               QStringLiteral("THE SELECTED MODEL DOES NOT SUPPORT REALTIME GENERATION."));
    }
    if (!resolutions(*selected).contains(resolution)) {
        return validationError(ModelValidationError::ResolutionUnsupported,
                               QStringLiteral("THE SELECTED RESOLUTION IS UNAVAILABLE FOR THIS MODEL."));
    }
    if (!creditsPerSecond(*selected, speed, resolution)) {
        return validationError(ModelValidationError::SpeedUnsupported,
                               QStringLiteral("THE SELECTED SPEED TIER IS UNAVAILABLE FOR THIS MODEL."));
    }
    return {};
}

const ModelVersion *ModelRegistry::resolveRealtimeVersion(QStringView modelId, ModelSpeed speed,
                                                           ModelResolution resolution,
                                                           const QVariantMap &bootstrap)
{
    if (!validateRealtimeSelection(modelId, speed, resolution, bootstrap).isValid())
        return nullptr;
    return version(modelId, ModelSurface::Realtime);
}

ModelValidationResult ModelRegistry::validatePrompt(const ModelVersion &version, QStringView prompt,
                                                     bool hasReferenceImage)
{
    if (version.maximumPromptCharacters > 0 && prompt.size() > version.maximumPromptCharacters) {
        return validationError(ModelValidationError::PromptTooLong,
                               QStringLiteral("PROMPT EXCEEDS THE MODEL'S MAXIMUM LENGTH."));
    }
    if (hasReferenceImage && !version.supportsReferenceImages) {
        return validationError(ModelValidationError::ReferenceUnsupported,
                               QStringLiteral("THE SELECTED MODEL DOES NOT SUPPORT REFERENCE IMAGES."));
    }

    const bool hasPrompt = !prompt.trimmed().isEmpty();
    const bool acceptsReferenceInsteadOfPrompt = version.family == ModelFamily::TryOn
        || (version.surface == ModelSurface::Batch && version.supportsReferenceImages);
    if (acceptsReferenceInsteadOfPrompt) {
        if (!hasPrompt && !hasReferenceImage) {
            return validationError(ModelValidationError::PromptOrReferenceRequired,
                                   version.family == ModelFamily::TryOn
                                       ? QStringLiteral("A PROMPT OR GARMENT REFERENCE IMAGE IS REQUIRED.")
                                       : QStringLiteral("A PROMPT OR REFERENCE IMAGE IS REQUIRED."));
        }
    } else if (!hasPrompt) {
        return validationError(ModelValidationError::PromptRequired,
                               QStringLiteral("A PROMPT IS REQUIRED FOR THE SELECTED MODEL."));
    }
    return {};
}
