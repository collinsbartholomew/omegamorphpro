#pragma once

#include <QString>
#include <QStringList>
#include <QStringView>
#include <QVariantMap>
#include <QVector>

#include <optional>
#include <span>

enum class ModelFamily {
    Lucy,
    Restyle,
    TryOn
};

enum class ModelSurface {
    Realtime,
    Batch
};

enum class ModelGenerationKind {
    Stream,
    Queue
};

enum class ModelOutput {
    Video
};

enum class ModelResolution {
    Hd720
};

enum class ModelSpeed {
    Standard,
    Fast
};

enum class ModelEndpointTransport {
    Http,
    WebSocket,
    Unavailable
};

enum class ModelEndpointMethod {
    None,
    Post,
    Connect,
    Message
};

enum class ModelParameterType {
    Identifier,
    String,
    Boolean,
    Enumeration,
    VideoStream,
    ImageBase64
};

enum class ModelParameterLocation {
    Body,
    Query,
    Message,
    Media
};

struct ModelCreditRate {
    ModelResolution resolution = ModelResolution::Hd720;
    int standardCreditsPerSecond = 0;
    std::optional<int> fastCreditsPerSecond;
};

struct ModelMedia {
    QString preview;
    QString poster;
    QString icon;
    QString hoverIcon;
    QStringList realtimeExamples;
    QStringList aboutClips;
};

struct ModelFamilyDefinition {
    ModelFamily family = ModelFamily::Lucy;
    QString id;
    QString title;
    QString description;
    QString realtimePageGroup;
    QString batchPageGroup;
    QString aboutHeadline;
    QString aboutDescription;
    QString batchAboutDescription;
    ModelMedia media;
};

struct ModelParameter {
    QString name;
    ModelParameterType type = ModelParameterType::String;
    ModelParameterLocation location = ModelParameterLocation::Message;
    bool required = false;
    bool nullable = false;
    QString description;
    QString defaultValue;
    QStringList options;
    int maximumLength = 0;
    qint64 maximumBytes = 0;
};

struct ModelEndpoint {
    QString name;
    QString summary;
    ModelEndpointTransport transport = ModelEndpointTransport::Unavailable;
    ModelEndpointMethod method = ModelEndpointMethod::None;
    QString pathTemplate;
    QString messageType;
    bool supported = false;
    QString unavailableReason;
    QVector<ModelParameter> parameters;
};

struct ModelApiDocumentation {
    QString documentationKey;
    QString summary;
    QVector<ModelEndpoint> endpoints;
};

struct ModelVersion {
    QString id;
    QString key;
    ModelFamily family = ModelFamily::Lucy;
    ModelSurface surface = ModelSurface::Realtime;
    QString pageGroup;
    QString title;
    QString description;
    QString versionLabel;
    QString dropdownLabel;
    QString dropdownDescription;
    ModelGenerationKind generationKind = ModelGenerationKind::Stream;
    ModelOutput output = ModelOutput::Video;
    QVector<ModelCreditRate> creditRates;
    bool supportsReferenceImages = false;
    bool supportsEnhancePrompt = true;
    bool generationSupported = true;
    QString generationDisabledReason;
    int maximumPromptCharacters = 3500;
    ModelApiDocumentation api;
};

enum class ModelValidationError {
    None,
    EmptyModelId,
    UnknownModel,
    SurfaceUnavailable,
    ModelNotAllowed,
    NoModelsAllowed,
    DefaultModelUnknown,
    DefaultModelNotAllowed,
    RealtimeRequired,
    ResolutionUnsupported,
    SpeedUnsupported,
    PromptRequired,
    PromptTooLong,
    PromptOrReferenceRequired,
    ReferenceUnsupported
};

struct ModelValidationResult {
    ModelValidationError error = ModelValidationError::None;
    QString message;

    [[nodiscard]] bool isValid() const noexcept { return error == ModelValidationError::None; }
    [[nodiscard]] explicit operator bool() const noexcept { return isValid(); }
};

class ModelRegistry final
{
public:
    ModelRegistry() = delete;

    [[nodiscard]] static std::span<const ModelFamilyDefinition> families() noexcept;
    [[nodiscard]] static std::span<const ModelVersion> versions() noexcept;
    [[nodiscard]] static const ModelFamilyDefinition *family(ModelFamily family) noexcept;
    [[nodiscard]] static const ModelFamilyDefinition *family(QStringView familyId) noexcept;
    [[nodiscard]] static const ModelFamilyDefinition *familyForModel(QStringView modelId);
    [[nodiscard]] static const ModelVersion *version(QStringView modelId, ModelSurface surface);
    [[nodiscard]] static const ModelVersion *versionFromKey(QStringView key);
    [[nodiscard]] static QVector<const ModelVersion *> versionsFor(ModelFamily family, std::optional<ModelSurface> surface = std::nullopt);
    [[nodiscard]] static const ModelVersion *defaultVersion(ModelFamily family, ModelSurface surface) noexcept;
    [[nodiscard]] static QVector<ModelSurface> surfaces(ModelFamily family);

    [[nodiscard]] static QString normalizeModelId(QStringView modelId);
    [[nodiscard]] static bool isKnownModelId(QStringView modelId);
    [[nodiscard]] static QStringView surfaceName(ModelSurface surface) noexcept;
    [[nodiscard]] static QStringView generationKindName(ModelGenerationKind kind) noexcept;
    [[nodiscard]] static QStringView outputName(ModelOutput output) noexcept;
    [[nodiscard]] static QStringView resolutionName(ModelResolution resolution) noexcept;
    [[nodiscard]] static QStringView speedName(ModelSpeed speed) noexcept;
    [[nodiscard]] static QStringView billingTierName(ModelSpeed speed) noexcept;
    [[nodiscard]] static std::optional<ModelSurface> surfaceFromName(QStringView name) noexcept;
    [[nodiscard]] static std::optional<ModelSpeed> speedFromName(QStringView name) noexcept;

    [[nodiscard]] static QVector<ModelResolution> resolutions(const ModelVersion &version);
    [[nodiscard]] static QVector<ModelSpeed> speeds(const ModelVersion &version, ModelResolution resolution);
    static void setBillingRates(double creditsPerSecond, double hdMultiplier);
    [[nodiscard]] static std::optional<double> creditsPerSecond(const ModelVersion &version, ModelSpeed speed, ModelResolution resolution = ModelResolution::Hd720) noexcept;

    [[nodiscard]] static QStringList allowedModelIds(const QVariantMap &bootstrap);
    [[nodiscard]] static QString defaultModelId(const QVariantMap &bootstrap);
    [[nodiscard]] static QVector<const ModelVersion *> allowedVersions(const QVariantMap &bootstrap, std::optional<ModelSurface> surface = std::nullopt);
    [[nodiscard]] static QVector<const ModelVersion *> allowedVersions(const QStringList &allowedIds, std::optional<ModelSurface> surface = std::nullopt);
    [[nodiscard]] static bool isModelAllowed(QStringView modelId, const QVariantMap &bootstrap);
    [[nodiscard]] static const ModelVersion *resolveDefaultVersion(const QVariantMap &bootstrap, ModelSurface surface = ModelSurface::Realtime);

    [[nodiscard]] static ModelValidationResult validateBootstrap(const QVariantMap &bootstrap);
    [[nodiscard]] static ModelValidationResult validateSelection(QStringView modelId, ModelSurface surface, const QVariantMap &bootstrap);
    [[nodiscard]] static ModelValidationResult validateRealtimeSelection(QStringView modelId, ModelSpeed speed, ModelResolution resolution, const QVariantMap &bootstrap);
    [[nodiscard]] static const ModelVersion *resolveRealtimeVersion(QStringView modelId, ModelSpeed speed, ModelResolution resolution, const QVariantMap &bootstrap);
    [[nodiscard]] static ModelValidationResult validatePrompt(const ModelVersion &version, QStringView prompt, bool hasReferenceImage = false);
};
