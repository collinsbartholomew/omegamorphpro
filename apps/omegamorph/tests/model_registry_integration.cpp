#include "model_registry_integration.h"

#include "models/BuiltinPresets.h"
#include "models/ModelRegistry.h"

#include <QtTest/QtTest>

#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QHash>
#include <QSet>

#include <algorithm>
#include <array>
#include <limits>
#include <optional>

namespace {

QString sourceFilePath(const QString &relativePath)
{
    return QDir(QStringLiteral(QT_TESTCASE_SOURCEDIR)).filePath(relativePath);
}

QString localAssetPath(const QString &resourceUrl)
{
    return sourceFilePath(QStringLiteral("resources/") + resourceUrl.mid(5));
}

QString batchUnavailableReason()
{
    return QStringLiteral("BATCH GENERATION IS UNAVAILABLE UNTIL THE RUST BACKEND EXPOSES A SUPPORTED JOB CONTRACT.");
}

const ModelEndpoint *endpointNamed(const ModelVersion &version, QStringView name)
{
    const auto it = std::find_if(version.api.endpoints.cbegin(), version.api.endpoints.cend(),
                                 [name](const ModelEndpoint &endpoint) {
        return endpoint.name == name;
    });
    return it == version.api.endpoints.cend() ? nullptr : &*it;
}

const ModelParameter *parameterNamed(const ModelEndpoint &endpoint, QStringView name)
{
    const auto it = std::find_if(endpoint.parameters.cbegin(), endpoint.parameters.cend(),
                                 [name](const ModelParameter &parameter) {
        return parameter.name == name;
    });
    return it == endpoint.parameters.cend() ? nullptr : &*it;
}

QStringList tierOptions(const ModelVersion &version, QStringView endpointName)
{
    const ModelEndpoint *endpoint = endpointNamed(version, endpointName);
    if (!endpoint)
        return {};
    const ModelParameter *tier = parameterNamed(*endpoint, QStringLiteral("tier"));
    return tier ? tier->options : QStringList{};
}

void verifyLocalAsset(const QString &resourceUrl, const QString &resourceBundle)
{
    QVERIFY2(resourceUrl.startsWith(QStringLiteral("qrc:/")), qPrintable(resourceUrl));
    const QFileInfo asset(localAssetPath(resourceUrl));
    QVERIFY2(asset.isFile(), qPrintable(asset.absoluteFilePath()));
    QVERIFY2(asset.size() > 0, qPrintable(asset.absoluteFilePath()));
    const QString alias = QStringLiteral("alias=\"") + resourceUrl.mid(5) + QLatin1Char('"');
    QVERIFY2(resourceBundle.contains(alias), qPrintable(alias));
}

} // namespace

void ModelRegistryIntegrationTest::versions_and_defaults()
{
    QCOMPARE(ModelRegistry::versions().size(), 12);
    QCOMPARE(ModelRegistry::families().size(), 3);
    QCOMPARE(ModelRegistry::versionsFor(ModelFamily::Lucy).size(), 6);
    QCOMPARE(ModelRegistry::versionsFor(ModelFamily::Restyle).size(), 2);
    QCOMPARE(ModelRegistry::versionsFor(ModelFamily::TryOn).size(), 4);

    const QSet<QString> expectedKeys{
        QStringLiteral("lucy-2.6|realtime"), QStringLiteral("lucy-2.5|realtime"),
        QStringLiteral("lucy-2.1|realtime"), QStringLiteral("lucy-2.6|batch"),
        QStringLiteral("lucy-2.5|batch"), QStringLiteral("lucy-2.1|batch"),
        QStringLiteral("lucy-restyle-2|realtime"), QStringLiteral("lucy-restyle-2|batch"),
        QStringLiteral("lucy-vton-3.6|realtime"), QStringLiteral("lucy-vton-3.5|realtime"),
        QStringLiteral("lucy-vton-3.6|batch"), QStringLiteral("lucy-vton-3.5|batch")
    };
    const QSet<QString> expectedIds{
        QStringLiteral("lucy-2.6"), QStringLiteral("lucy-2.5"), QStringLiteral("lucy-2.1"),
        QStringLiteral("lucy-restyle-2"), QStringLiteral("lucy-vton-3.6"),
        QStringLiteral("lucy-vton-3.5")
    };
    QSet<QString> actualKeys;
    QSet<QString> actualIds;
    for (const ModelVersion &version : ModelRegistry::versions()) {
        actualKeys.insert(version.key);
        actualIds.insert(version.id);
        QCOMPARE(version.key, version.id + QLatin1Char('|') + ModelRegistry::surfaceName(version.surface));
        QVERIFY(version.output == ModelOutput::Video);
        QVERIFY(version.generationKind == (version.surface == ModelSurface::Realtime
                                               ? ModelGenerationKind::Stream
                                               : ModelGenerationKind::Queue));
        QVERIFY(version.generationSupported == (version.surface == ModelSurface::Realtime));
        QCOMPARE(version.api.documentationKey, version.key);
        QVERIFY(ModelRegistry::familyForModel(version.id) == ModelRegistry::family(version.family));
        const ModelFamilyDefinition *family = ModelRegistry::family(version.family);
        QVERIFY(family);
        QCOMPARE(version.pageGroup, version.surface == ModelSurface::Realtime
                                        ? family->realtimePageGroup : family->batchPageGroup);
        if (version.surface == ModelSurface::Realtime) {
            QVERIFY(version.generationDisabledReason.isEmpty());
            QVERIFY(!version.api.endpoints.isEmpty());
            for (const ModelEndpoint &endpoint : version.api.endpoints) {
                QVERIFY(endpoint.supported);
                QVERIFY(endpoint.unavailableReason.isEmpty());
            }
        } else {
            QCOMPARE(version.generationDisabledReason, batchUnavailableReason());
            QCOMPARE(version.api.summary, batchUnavailableReason());
            QCOMPARE(version.api.endpoints.size(), 1);
            const ModelEndpoint &endpoint = version.api.endpoints.front();
            QVERIFY(!endpoint.supported);
            QVERIFY(endpoint.transport == ModelEndpointTransport::Unavailable);
            QVERIFY(endpoint.method == ModelEndpointMethod::None);
            QVERIFY(endpoint.pathTemplate.isEmpty());
            QVERIFY(endpoint.parameters.isEmpty());
            QCOMPARE(endpoint.summary, batchUnavailableReason());
            QCOMPARE(endpoint.unavailableReason, batchUnavailableReason());
        }
    }
    QCOMPARE(actualKeys.size(), expectedKeys.size());
    for (const QString &key : expectedKeys)
        QVERIFY2(actualKeys.contains(key), qPrintable(key));
    QCOMPARE(actualIds.size(), expectedIds.size());
    for (const QString &id : expectedIds)
        QVERIFY2(actualIds.contains(id), qPrintable(id));

    for (const ModelFamily family : {ModelFamily::Lucy, ModelFamily::Restyle, ModelFamily::TryOn}) {
        const ModelVersion *realtime = ModelRegistry::defaultVersion(family, ModelSurface::Realtime);
        const ModelVersion *batch = ModelRegistry::defaultVersion(family, ModelSurface::Batch);
        QVERIFY(realtime && batch);
        QCOMPARE(realtime->id, batch->id);
        QVERIFY(ModelRegistry::version(realtime->id, ModelSurface::Realtime) == realtime);
        QVERIFY(ModelRegistry::version(batch->id, ModelSurface::Batch) == batch);
        const QVector<ModelSurface> surfaces = ModelRegistry::surfaces(family);
        QCOMPARE(surfaces.size(), 2);
        QVERIFY(surfaces.contains(ModelSurface::Realtime));
        QVERIFY(surfaces.contains(ModelSurface::Batch));
    }
    QCOMPARE(ModelRegistry::defaultVersion(ModelFamily::Lucy, ModelSurface::Realtime)->id,
             QStringLiteral("lucy-2.6"));
    QCOMPARE(ModelRegistry::defaultVersion(ModelFamily::Restyle, ModelSurface::Realtime)->id,
             QStringLiteral("lucy-restyle-2"));
    QCOMPARE(ModelRegistry::defaultVersion(ModelFamily::TryOn, ModelSurface::Realtime)->id,
             QStringLiteral("lucy-vton-3.6"));
}

void ModelRegistryIntegrationTest::keys_and_aliases()
{
    QCOMPARE(ModelRegistry::normalizeModelId(QStringLiteral(" lucy-latest ")), QStringLiteral("lucy-2.6"));
    QVERIFY(ModelRegistry::isKnownModelId(QStringLiteral("lucy-latest")));
    QVERIFY(!ModelRegistry::isKnownModelId(QStringLiteral("unknown")));
    for (const ModelVersion &version : ModelRegistry::versions()) {
        QVERIFY(!version.key.isEmpty());
        QCOMPARE(ModelRegistry::versionFromKey(version.key), &version);
        QCOMPARE(ModelRegistry::versionFromKey(version.id + QStringLiteral("|")
                                                   + ModelRegistry::surfaceName(version.surface)),
                 &version);
    }
    QCOMPARE(ModelRegistry::versionFromKey(QStringLiteral(" lucy-latest|realtime ")),
             ModelRegistry::version(QStringLiteral("lucy-2.6"), ModelSurface::Realtime));
    for (const QString &key : {QString(), QStringLiteral("lucy-2.6"), QStringLiteral("lucy-2.6|"),
                               QStringLiteral("lucy-2.6|invalid"), QStringLiteral("|realtime"),
                               QStringLiteral("unknown|realtime")}) {
        QVERIFY2(!ModelRegistry::versionFromKey(key), qPrintable(key));
    }
    QVERIFY(ModelRegistry::surfaceFromName(QStringLiteral("realtime")).has_value());
    QVERIFY(ModelRegistry::surfaceFromName(QStringLiteral("batch")).has_value());
    QVERIFY(!ModelRegistry::surfaceFromName(QStringLiteral("api")).has_value());
    QVERIFY(ModelRegistry::speedFromName(QStringLiteral(" hd ")).value() == ModelSpeed::Fast);
    QCOMPARE(ModelRegistry::billingTierName(ModelSpeed::Fast), QStringView{u"hd"});
    QCOMPARE(ModelRegistry::billingTierName(ModelSpeed::Standard), QStringView{u"standard"});
}

void ModelRegistryIntegrationTest::rates_and_capabilities()
{
    struct ExpectedContract {
        const char *key;
        double standardCredits;
        std::optional<double> fastCredits;
        bool referenceImages;
    };
    const std::array expected{
        ExpectedContract{"lucy-2.6|realtime", 2, 4, true},
        ExpectedContract{"lucy-2.5|realtime", 2, 4, true},
        ExpectedContract{"lucy-2.1|realtime", 2, std::nullopt, false},
        ExpectedContract{"lucy-2.6|batch", 4, std::nullopt, true},
        ExpectedContract{"lucy-2.5|batch", 4, std::nullopt, true},
        ExpectedContract{"lucy-2.1|batch", 4, std::nullopt, true},
        ExpectedContract{"lucy-restyle-2|realtime", 1, std::nullopt, false},
        ExpectedContract{"lucy-restyle-2|batch", 1, std::nullopt, false},
        ExpectedContract{"lucy-vton-3.6|realtime", 2, 4, true},
        ExpectedContract{"lucy-vton-3.5|realtime", 2, 4, true},
        ExpectedContract{"lucy-vton-3.6|batch", 4, std::nullopt, true},
        ExpectedContract{"lucy-vton-3.5|batch", 4, std::nullopt, true}
    };

    for (const ModelVersion &version : ModelRegistry::versions()) {
        const auto expectedIt = std::find_if(expected.cbegin(), expected.cend(),
                                             [&version](const ExpectedContract &candidate) {
            return version.key == QLatin1String(candidate.key);
        });
        QVERIFY2(expectedIt != expected.cend(), qPrintable(version.key));
        if (expectedIt == expected.cend())
            continue;

        QCOMPARE(version.supportsReferenceImages, expectedIt->referenceImages);
        QVERIFY(version.supportsEnhancePrompt);
        QCOMPARE(version.maximumPromptCharacters, 3500);
        QCOMPARE(version.creditRates.size(), 1);
        QCOMPARE(ModelRegistry::resolutions(version).size(), 1);
        QVERIFY(ModelRegistry::resolutions(version).contains(ModelResolution::Hd720));
        QCOMPARE(ModelRegistry::creditsPerSecond(version, ModelSpeed::Standard).value(),
                 expectedIt->standardCredits);
        const std::optional<double> fast = ModelRegistry::creditsPerSecond(version, ModelSpeed::Fast);
        QCOMPARE(fast.has_value(), expectedIt->fastCredits.has_value());
        if (expectedIt->fastCredits)
            QCOMPARE(fast.value(), expectedIt->fastCredits.value());
        const QVector<ModelSpeed> speeds = ModelRegistry::speeds(version, ModelResolution::Hd720);
        QCOMPARE(speeds.size(), expectedIt->fastCredits ? 2 : 1);
        QVERIFY(speeds.contains(ModelSpeed::Standard));
        QCOMPARE(speeds.contains(ModelSpeed::Fast), expectedIt->fastCredits.has_value());

        if (version.surface == ModelSurface::Batch)
            continue;

        const QStringList expectedTiers = expectedIt->fastCredits
            ? QStringList{QStringLiteral("standard"), QStringLiteral("hd")}
            : QStringList{QStringLiteral("standard")};
        QCOMPARE(tierOptions(version, QStringLiteral("DECLARE REALTIME SESSION")), expectedTiers);
        QVERIFY(tierOptions(version, QStringLiteral("OPEN REALTIME SIGNALING")).isEmpty());

        const ModelEndpoint *start = endpointNamed(version, QStringLiteral("DECLARE REALTIME SESSION"));
        const ModelEndpoint *signaling = endpointNamed(version, QStringLiteral("OPEN REALTIME SIGNALING"));
        const ModelEndpoint *prompt = endpointNamed(version, QStringLiteral("SUBMIT PROMPT"));
        const ModelEndpoint *reference = endpointNamed(version, QStringLiteral("SET REFERENCE IMAGE"));
        QVERIFY(start && signaling && prompt);
        QVERIFY(endpointNamed(version, QStringLiteral("END REALTIME SESSION")));
        QCOMPARE(signaling->pathTemplate, QStringLiteral("/api/v1/realtime/v1/stream"));
        QCOMPARE(prompt->pathTemplate, QStringLiteral("/api/v1/realtime/v1/stream"));
        QVERIFY(!signaling->pathTemplate.contains(QStringLiteral("/api/v1/realtime?")));
        QVERIFY(!parameterNamed(*signaling, QStringLiteral("tier")));
        QVERIFY(parameterNamed(*signaling, QStringLiteral("api_key")));
        QVERIFY(parameterNamed(*signaling, QStringLiteral("user_agent")));
        QCOMPARE(version.api.endpoints.size(), expectedIt->referenceImages ? 5 : 4);
        QCOMPARE(reference != nullptr, expectedIt->referenceImages);

        const ModelParameter *startModel = parameterNamed(*start, QStringLiteral("model"));
        QVERIFY(startModel);
        QCOMPARE(startModel->defaultValue, version.id);
        QCOMPARE(startModel->options, QStringList{version.id});
        const ModelParameter *promptParameter = parameterNamed(*prompt, QStringLiteral("prompt"));
        QVERIFY(promptParameter);
        QCOMPARE(promptParameter->required, version.family != ModelFamily::TryOn);
        QCOMPARE(promptParameter->maximumLength, 3500);
        QVERIFY(parameterNamed(*prompt, QStringLiteral("enhance_prompt")));

        const ModelParameter *stream = parameterNamed(*signaling, QStringLiteral("stream"));
        QVERIFY(stream);
        const QString expectedDimensions = version.id == QStringLiteral("lucy-2.1")
            ? QStringLiteral("1088x624")
            : version.family == ModelFamily::Restyle ? QStringLiteral("1280x704")
                                                     : QStringLiteral("1280x720");
        QVERIFY2(stream->description.contains(expectedDimensions), qPrintable(stream->description));
        QVERIFY(stream->description.contains(QStringLiteral("30 FRAMES PER SECOND")));

        if (reference) {
            const ModelParameter *image = parameterNamed(*reference, QStringLiteral("image_data"));
            QVERIFY(image);
            QVERIFY(!image->required);
            QVERIFY(image->nullable);
            QCOMPARE(image->maximumBytes, 6LL * 1024LL * 1024LL);
            QCOMPARE(reference->pathTemplate, QStringLiteral("/api/v1/realtime/v1/stream"));
            QVERIFY(parameterNamed(*reference, QStringLiteral("enhance_prompt")));
            QVERIFY(parameterNamed(*reference, QStringLiteral("prompt")));
        }
    }
}

void ModelRegistryIntegrationTest::billing_rates_follow_bootstrap_values()
{
    const ModelVersion *lucy = ModelRegistry::version(QStringLiteral("lucy-2.6"), ModelSurface::Realtime);
    const ModelVersion *restyle = ModelRegistry::version(QStringLiteral("lucy-restyle-2"), ModelSurface::Realtime);
    const ModelVersion *oldLucy = ModelRegistry::version(QStringLiteral("lucy-2.1"), ModelSurface::Realtime);
    const ModelVersion *batchLucy = ModelRegistry::version(QStringLiteral("lucy-2.6"), ModelSurface::Batch);
    QVERIFY(lucy && restyle && oldLucy && batchLucy);

    QCOMPARE(ModelRegistry::creditsPerSecond(*lucy, ModelSpeed::Standard).value(), 2.0);
    QCOMPARE(ModelRegistry::creditsPerSecond(*lucy, ModelSpeed::Fast).value(), 4.0);
    QCOMPARE(ModelRegistry::creditsPerSecond(*restyle, ModelSpeed::Standard).value(), 1.0);
    QCOMPARE(ModelRegistry::creditsPerSecond(*batchLucy, ModelSpeed::Standard).value(), 4.0);

    ModelRegistry::setBillingRates(6.0, 1.5);
    QCOMPARE(ModelRegistry::creditsPerSecond(*lucy, ModelSpeed::Standard).value(), 6.0);
    QCOMPARE(ModelRegistry::creditsPerSecond(*lucy, ModelSpeed::Fast).value(), 9.0);
    QCOMPARE(ModelRegistry::creditsPerSecond(*restyle, ModelSpeed::Standard).value(), 6.0);
    QCOMPARE(ModelRegistry::creditsPerSecond(*batchLucy, ModelSpeed::Standard).value(), 6.0);
    QVERIFY(!ModelRegistry::creditsPerSecond(*oldLucy, ModelSpeed::Fast).has_value());
    QVERIFY(!ModelRegistry::creditsPerSecond(*batchLucy, ModelSpeed::Fast).has_value());

    const QVector<ModelSpeed> lucySpeeds = ModelRegistry::speeds(*lucy, ModelResolution::Hd720);
    QCOMPARE(lucySpeeds.size(), 2);
    QVERIFY(lucySpeeds.contains(ModelSpeed::Standard));
    QVERIFY(lucySpeeds.contains(ModelSpeed::Fast));
    const QVector<ModelSpeed> oldLucySpeeds = ModelRegistry::speeds(*oldLucy, ModelResolution::Hd720);
    QCOMPARE(oldLucySpeeds.size(), 1);
    QVERIFY(oldLucySpeeds.contains(ModelSpeed::Standard));
    QVERIFY(ModelRegistry::validateRealtimeSelection(QStringLiteral("lucy-2.6"), ModelSpeed::Fast,
                                                      ModelResolution::Hd720, {}).isValid());
    QCOMPARE(ModelRegistry::validateRealtimeSelection(QStringLiteral("lucy-2.1"), ModelSpeed::Fast,
                                                       ModelResolution::Hd720, {}).error,
             ModelValidationError::SpeedUnsupported);

    ModelRegistry::setBillingRates(6.5, 2.0);
    QCOMPARE(ModelRegistry::creditsPerSecond(*lucy, ModelSpeed::Standard).value(), 6.5);
    QCOMPARE(ModelRegistry::creditsPerSecond(*lucy, ModelSpeed::Fast).value(), 13.0);

    ModelRegistry::setBillingRates(std::numeric_limits<double>::quiet_NaN(), 1.5);
    QCOMPARE(ModelRegistry::creditsPerSecond(*lucy, ModelSpeed::Standard).value(), 6.5);
    ModelRegistry::setBillingRates(6.0, 0.0);
    QCOMPARE(ModelRegistry::creditsPerSecond(*lucy, ModelSpeed::Standard).value(), 6.5);
    ModelRegistry::setBillingRates(-1.0, 1.5);
    QCOMPARE(ModelRegistry::creditsPerSecond(*lucy, ModelSpeed::Fast).value(), 13.0);
    ModelRegistry::setBillingRates(std::numeric_limits<double>::infinity(), 1.5);
    QCOMPARE(ModelRegistry::creditsPerSecond(*lucy, ModelSpeed::Standard).value(), 6.5);
}

void ModelRegistryIntegrationTest::media_and_resource_paths()
{
    QFile resourceFile(sourceFilePath(QStringLiteral("resources/resources.qrc")));
    QVERIFY(resourceFile.open(QIODevice::ReadOnly));
    const QString resourceBundle = QString::fromUtf8(resourceFile.readAll());

    for (const ModelFamilyDefinition &family : ModelRegistry::families()) {
        QVERIFY(!family.id.isEmpty());
        QVERIFY(!family.title.isEmpty());
        QVERIFY(!family.aboutHeadline.isEmpty());
        QVERIFY(!family.aboutDescription.isEmpty());
        QString expectedBatchAbout;
        switch (family.family) {
        case ModelFamily::Lucy:
            expectedBatchAbout = QStringLiteral("EDIT ENTIRE VIDEOS WITH TEXT PROMPTS AND OPTIONAL REFERENCE IMAGES. LUCY SUPPORTS VIDEOS UP TO 30 MINUTES, MAKING IT EASY TO EDIT FULL VIDEOS FROM START TO FINISH IN A SINGLE WORKFLOW.");
            break;
        case ModelFamily::Restyle:
            expectedBatchAbout = QStringLiteral("APPLY A NEW VISUAL STYLE TO ENTIRE VIDEOS - NOT JUST SHORT SCENES. LSD LONG-FORM SUPPORTS VIDEOS OF ANY LENGTH UP TO 30 MINUTES, MAKING IT EASY TO RESTYLE FULL VIDEOS FROM START TO FINISH IN A SINGLE WORKFLOW.");
            break;
        case ModelFamily::TryOn:
            expectedBatchAbout = QStringLiteral("APPLY GARMENTS TO A FULL-LENGTH VIDEO IN ONE SHOT. UPLOAD A VIDEO OF A PERSON ALONG WITH A REFERENCE IMAGE OF THE OUTFIT — OR DESCRIBE IT WITH A PROMPT — AND LUCY VIRTUAL TRY-ON DRESSES THE SUBJECT REALISTICALLY, PRESERVING MOTION, BODY SHAPE, AND THE SURROUNDING SCENE FROM THE ORIGINAL CLIP.");
            break;
        }
        QCOMPARE(family.batchAboutDescription, expectedBatchAbout);
        QVERIFY(family.media.preview.startsWith(QStringLiteral("qrc:/")));
        QVERIFY(family.media.poster.endsWith(QStringLiteral(".webp")));
        QVERIFY(!family.media.poster.endsWith(QStringLiteral(".avif")));
        verifyLocalAsset(family.media.preview, resourceBundle);
        verifyLocalAsset(family.media.poster, resourceBundle);
        verifyLocalAsset(family.media.icon, resourceBundle);
        verifyLocalAsset(family.media.hoverIcon, resourceBundle);
        QCOMPARE(family.media.realtimeExamples.size(), 3);
        const int expectedAboutClips = family.family == ModelFamily::TryOn ? 2 : 3;
        QCOMPARE(family.media.aboutClips.size(), expectedAboutClips);
        for (const QString &path : family.media.realtimeExamples)
            verifyLocalAsset(path, resourceBundle);
        for (const QString &path : family.media.aboutClips) {
            QVERIFY(!path.endsWith(QStringLiteral("02.mp4")) || family.family != ModelFamily::TryOn);
            verifyLocalAsset(path, resourceBundle);
        }
    }

    const QString missingTryOnClip = QStringLiteral("qrc:/models/about/lucy-vton/02.mp4");
    QVERIFY(!QFileInfo::exists(localAssetPath(missingTryOnClip)));
    QVERIFY(!resourceBundle.contains(QStringLiteral("alias=\"models/about/lucy-vton/02.mp4\"")));
    for (const ModelFamilyDefinition &family : ModelRegistry::families())
        QVERIFY(!family.media.aboutClips.contains(missingTryOnClip));

    const QVector<PresetEntry> presets = builtInPresets();
    QCOMPARE(presets.size(), 51);
    QSet<QString> ids;
    QSet<QString> referencedAssets;
    QHash<QString, int> kindCounts;
    for (const PresetEntry &preset : presets) {
        QVERIFY(!preset.id.isEmpty());
        QVERIFY(!ids.contains(preset.id));
        ids.insert(preset.id);
        QVERIFY(!preset.name.trimmed().isEmpty());
        QVERIFY(!preset.shortPrompt.trimmed().isEmpty());
        QVERIFY(!preset.prompt.trimmed().isEmpty());
        QVERIFY(ModelRegistry::family(preset.modelFamily));
        QCOMPARE(preset.source, QStringLiteral("builtin"));
        QCOMPARE(preset.visibility, QStringLiteral("private"));
        QCOMPARE(preset.syncState, QStringLiteral("builtin"));
        kindCounts[preset.kind]++;

        if (preset.kind == QStringLiteral("restyle")) {
            QVERIFY(preset.imageUrl.isEmpty());
            QVERIFY(preset.thumbnailUrl.isEmpty());
            QCOMPARE(preset.mode, QStringLiteral("prompt"));
        } else if (preset.kind == QStringLiteral("garment")) {
            QVERIFY(!preset.imageUrl.isEmpty());
            QCOMPARE(preset.mode, QStringLiteral("garment"));
        } else if (preset.kind == QStringLiteral("character") || !preset.imageUrl.isEmpty()) {
            QCOMPARE(preset.mode, QStringLiteral("character"));
        } else {
            QCOMPARE(preset.mode, QStringLiteral("prompt"));
        }

        for (const QString &asset : {preset.imageUrl, preset.thumbnailUrl}) {
            if (asset.isEmpty())
                continue;
            referencedAssets.insert(asset);
            verifyLocalAsset(asset, resourceBundle);
        }
    }
    QCOMPARE(ids.size(), 51);
    QCOMPARE(kindCounts.value(QStringLiteral("restyle")), 21);
    QCOMPARE(kindCounts.value(QStringLiteral("short")), 11);
    QCOMPARE(kindCounts.value(QStringLiteral("character")), 15);
    QCOMPARE(kindCounts.value(QStringLiteral("garment")), 4);
    QCOMPARE(referencedAssets.size(), 22);
}

void ModelRegistryIntegrationTest::bootstrap_and_prompt_validation()
{
    QCOMPARE(ModelRegistry::allowedModelIds({}),
             QStringList({QStringLiteral("lucy-2.1"), QStringLiteral("lucy-2.5"),
                          QStringLiteral("lucy-2.6"), QStringLiteral("lucy-restyle-2")}));
    QCOMPARE(ModelRegistry::defaultModelId({}), QStringLiteral("lucy-2.6"));
    QVERIFY(ModelRegistry::validateBootstrap({}).isValid());

    const QStringList defaultOfferedIds = ModelRegistry::allowedModelIds({});
    QVERIFY(!defaultOfferedIds.contains(QStringLiteral("lucy-vton-3.5")));
    QVERIFY(!defaultOfferedIds.contains(QStringLiteral("lucy-vton-3.6")));
    const QVector<const ModelVersion *> defaultOffered = ModelRegistry::allowedVersions(QVariantMap{}, ModelSurface::Realtime);
    QCOMPARE(defaultOffered.size(), 4);
    for (const ModelVersion *offered : defaultOffered) {
        QVERIFY(offered);
        QVERIFY(defaultOfferedIds.contains(offered->id));
        QVERIFY(offered->generationSupported);
        const ModelVersion *sessionVersion = ModelRegistry::resolveRealtimeVersion(
            offered->id, ModelSpeed::Standard, ModelResolution::Hd720, {});
        QVERIFY(sessionVersion == offered);
    }
    QVERIFY(!ModelRegistry::resolveRealtimeVersion(QStringLiteral("lucy-vton-3.6"), ModelSpeed::Standard,
                                                    ModelResolution::Hd720, {}));

    const QVariantMap bootstrap{{QStringLiteral("decart"), QVariantMap{
        {QStringLiteral("allowed_models"), QStringList{QStringLiteral("lucy-2.6"),
                                                        QStringLiteral("lucy-restyle-2"),
                                                        QStringLiteral("lucy-vton-3.6")}},
        {QStringLiteral("default_model"), QStringLiteral("lucy-2.6")}
    }}};
    QVERIFY(ModelRegistry::validateBootstrap(bootstrap).isValid());
    QVERIFY(ModelRegistry::allowedModelIds(bootstrap).contains(QStringLiteral("lucy-vton-3.6")));
    const QVector<const ModelVersion *> customOffered = ModelRegistry::allowedVersions(bootstrap, ModelSurface::Realtime);
    QCOMPARE(customOffered.size(), 3);
    for (const ModelVersion *offered : customOffered) {
        QVERIFY(offered);
        QVERIFY(ModelRegistry::allowedModelIds(bootstrap).contains(offered->id));
        QVERIFY(ModelRegistry::resolveRealtimeVersion(offered->id, ModelSpeed::Standard,
                                                       ModelResolution::Hd720, bootstrap));
    }
    const ModelVersion *lucy = ModelRegistry::resolveDefaultVersion(bootstrap);
    QVERIFY(lucy);
    QCOMPARE(lucy->surface, ModelSurface::Realtime);
    QCOMPARE(ModelRegistry::resolveDefaultVersion(bootstrap, ModelSurface::Batch),
             ModelRegistry::version(QStringLiteral("lucy-2.6"), ModelSurface::Batch));
    QVERIFY(ModelRegistry::validateSelection(QStringLiteral("lucy-2.6"), ModelSurface::Batch,
                                              bootstrap).isValid());
    QVERIFY(ModelRegistry::validateRealtimeSelection(QStringLiteral("lucy-2.6"), ModelSpeed::Fast,
                                                      ModelResolution::Hd720, bootstrap).isValid());

    const ModelVersion *oldLucy = ModelRegistry::version(QStringLiteral("lucy-2.1"), ModelSurface::Realtime);
    const ModelVersion *batchOldLucy = ModelRegistry::version(QStringLiteral("lucy-2.1"), ModelSurface::Batch);
    const ModelVersion *restyle = ModelRegistry::version(QStringLiteral("lucy-restyle-2"), ModelSurface::Realtime);
    const ModelVersion *batchRestyle = ModelRegistry::version(QStringLiteral("lucy-restyle-2"), ModelSurface::Batch);
    const ModelVersion *tryon = ModelRegistry::version(QStringLiteral("lucy-vton-3.6"), ModelSurface::Realtime);
    QVERIFY(oldLucy && batchOldLucy && restyle && batchRestyle && tryon);

    const QVariantMap allModels{{QStringLiteral("decart"), QVariantMap{
        {QStringLiteral("allowed_models"), QStringList{QStringLiteral("lucy-2.1"),
                                                        QStringLiteral("lucy-restyle-2"),
                                                        QStringLiteral("lucy-vton-3.6")}},
        {QStringLiteral("default_model"), QStringLiteral("lucy-2.1")}
    }}};
    QCOMPARE(ModelRegistry::validateRealtimeSelection(QStringLiteral("lucy-2.1"), ModelSpeed::Fast,
                                                       ModelResolution::Hd720, allModels).error,
             ModelValidationError::SpeedUnsupported);
    QCOMPARE(ModelRegistry::validateRealtimeSelection(QStringLiteral("lucy-restyle-2"), ModelSpeed::Fast,
                                                       ModelResolution::Hd720, allModels).error,
             ModelValidationError::SpeedUnsupported);
    QVERIFY(ModelRegistry::validateRealtimeSelection(QStringLiteral("lucy-2.1"), ModelSpeed::Standard,
                                                      ModelResolution::Hd720, allModels).isValid());
    QVERIFY(ModelRegistry::validateRealtimeSelection(QStringLiteral("lucy-vton-3.6"), ModelSpeed::Fast,
                                                      ModelResolution::Hd720, allModels).isValid());
    QVERIFY(!ModelRegistry::resolveRealtimeVersion(QStringLiteral("lucy-2.1"), ModelSpeed::Fast,
                                                    ModelResolution::Hd720, allModels));
    QVERIFY(!ModelRegistry::resolveRealtimeVersion(QStringLiteral("lucy-restyle-2"), ModelSpeed::Fast,
                                                    ModelResolution::Hd720, allModels));

    const QVariantMap aliasBootstrap{{QStringLiteral("decart"), QVariantMap{
        {QStringLiteral("allowed_models"), QStringList{QStringLiteral("lucy-latest"),
                                                        QStringLiteral("lucy-restyle-2"),
                                                        QStringLiteral("lucy-vton-3.5"),
                                                        QStringLiteral("unknown")}},
        {QStringLiteral("default_model"), QStringLiteral("lucy-latest")}
    }}};
    QVERIFY(ModelRegistry::validateBootstrap(aliasBootstrap).isValid());
    QCOMPARE(ModelRegistry::allowedModelIds(aliasBootstrap),
             QStringList({QStringLiteral("lucy-2.6"), QStringLiteral("lucy-restyle-2"),
                          QStringLiteral("lucy-vton-3.5")}));
    QVERIFY(!ModelRegistry::allowedModelIds(aliasBootstrap).contains(QStringLiteral("unknown")));
    const ModelVersion *aliasSession = ModelRegistry::resolveRealtimeVersion(
        QStringLiteral(" lucy-latest "), ModelSpeed::Fast, ModelResolution::Hd720, aliasBootstrap);
    QVERIFY(aliasSession);
    QCOMPARE(aliasSession, ModelRegistry::version(QStringLiteral("lucy-2.6"), ModelSurface::Realtime));
    QCOMPARE(aliasSession->id, QStringLiteral("lucy-2.6"));
    QCOMPARE(ModelRegistry::resolveDefaultVersion(aliasBootstrap), aliasSession);
    QVERIFY(!ModelRegistry::resolveRealtimeVersion(QStringLiteral("lucy-2.5"), ModelSpeed::Standard,
                                                    ModelResolution::Hd720, aliasBootstrap));
    for (const ModelVersion *offered : ModelRegistry::allowedVersions(aliasBootstrap, ModelSurface::Realtime)) {
        QVERIFY(offered);
        QVERIFY(ModelRegistry::allowedModelIds(aliasBootstrap).contains(offered->id));
        QVERIFY(ModelRegistry::resolveRealtimeVersion(offered->id, ModelSpeed::Standard,
                                                       ModelResolution::Hd720, aliasBootstrap));
    }

    QVERIFY(ModelRegistry::validatePrompt(*lucy, QStringLiteral("Edit the background")).isValid());
    QCOMPARE(ModelRegistry::validatePrompt(*lucy, QStringLiteral(" ")).error,
             ModelValidationError::PromptRequired);
    QCOMPARE(ModelRegistry::validatePrompt(*lucy, QStringLiteral(" "), true).error,
             ModelValidationError::PromptRequired);
    QVERIFY(ModelRegistry::validatePrompt(*lucy, QStringLiteral("Edit"), true).isValid());
    QCOMPARE(ModelRegistry::validatePrompt(*oldLucy, QStringLiteral("Edit"), true).error,
             ModelValidationError::ReferenceUnsupported);
    QCOMPARE(ModelRegistry::validatePrompt(*restyle, QStringLiteral(" ")).error,
             ModelValidationError::PromptRequired);
    QCOMPARE(ModelRegistry::validatePrompt(*tryon, QStringLiteral(" ")).error,
             ModelValidationError::PromptOrReferenceRequired);
    QVERIFY(ModelRegistry::validatePrompt(*tryon, QStringLiteral(" "), true).isValid());
    QVERIFY(ModelRegistry::validatePrompt(*tryon, QStringLiteral("Dress the subject")).isValid());

    QCOMPARE(ModelRegistry::validatePrompt(*batchOldLucy, QStringLiteral(" ")).error,
             ModelValidationError::PromptOrReferenceRequired);
    QVERIFY(ModelRegistry::validatePrompt(*batchOldLucy, QStringLiteral(" "), true).isValid());
    QVERIFY(ModelRegistry::validatePrompt(*batchOldLucy, QStringLiteral("Edit the full video")).isValid());
    QVERIFY(ModelRegistry::validatePrompt(*batchOldLucy, QStringLiteral("Edit the full video"), true).isValid());
    QCOMPARE(ModelRegistry::validatePrompt(*batchRestyle, QStringLiteral(" ")).error,
             ModelValidationError::PromptRequired);
    QCOMPARE(ModelRegistry::validatePrompt(*batchRestyle, QStringLiteral("Style"), true).error,
             ModelValidationError::ReferenceUnsupported);
    QVERIFY(ModelRegistry::validatePrompt(*batchRestyle, QStringLiteral("Style")).isValid());

    const QString tooLong(3501, QLatin1Char('x'));
    QCOMPARE(ModelRegistry::validatePrompt(*lucy, tooLong).error, ModelValidationError::PromptTooLong);

    const QVariantMap unknownDefault{{QStringLiteral("decart"), QVariantMap{
        {QStringLiteral("default_model"), QStringLiteral("unknown")}
    }}};
    QCOMPARE(ModelRegistry::validateBootstrap(unknownDefault).error, ModelValidationError::DefaultModelUnknown);
    const QVariantMap disallowedDefault{{QStringLiteral("decart"), QVariantMap{
        {QStringLiteral("allowed_models"), QStringList{QStringLiteral("lucy-2.1")}},
        {QStringLiteral("default_model"), QStringLiteral("lucy-2.6")}
    }}};
    QCOMPARE(ModelRegistry::validateBootstrap(disallowedDefault).error,
             ModelValidationError::DefaultModelNotAllowed);
    QVERIFY(!ModelRegistry::resolveDefaultVersion(disallowedDefault));
}

QTEST_GUILESS_MAIN(ModelRegistryIntegrationTest)
