#include <QtTest/QtTest>
#include <QDir>
#include <QFile>
#include <QGuiApplication>
#include <QJsonDocument>
#include <QJsonObject>
#include <QPointer>
#include <QSet>
#include <QSettings>
#include <QStandardPaths>
#include <QStringList>
#include <QTemporaryDir>

#include <cstddef>

#include "I18nManager.h"
#include "core/LocaleController.h"
#include "core/MediaController.h"
#include "core/Settings.h"
#include "models/BuiltinPresets.h"
#include "models/ModelRegistry.h"
#include "services/ApiClient.h"

namespace {

// The localization tests share one settings store with the application
// (Settings and I18nManager both use the "OmegaMorph" organization and
// application names), so the helpers below always address that store.
QString omegaMorphSettingsStore()
{
    return QStringLiteral("OmegaMorph");
}

void clearOmegaMorphSettings()
{
    QSettings settings(omegaMorphSettingsStore(), omegaMorphSettingsStore());
    settings.clear();
    settings.sync();
}

QString translationCacheDirectory()
{
    return QStandardPaths::writableLocation(QStandardPaths::AppConfigLocation)
           + QStringLiteral("/translations");
}

void removeTranslationCaches()
{
    QDir(translationCacheDirectory()).removeRecursively();
}

QString translationCachePath(const QString &language)
{
    return translationCacheDirectory() + QLatin1Char('/') + language + QStringLiteral(".json");
}

void writeTranslationCache(const QString &language, const QByteArray &payload)
{
    const QString path = translationCachePath(language);
    QDir().mkpath(QFileInfo(path).absolutePath());
    QFile file(path);
    if (file.open(QIODevice::WriteOnly)) {
        file.write(payload);
        file.close();
    }
}

QByteArray translationCachePayload(const QByteArray &context, const QByteArray &source,
                                   const QByteArray &translation)
{
    QJsonObject entries;
    entries.insert(QString::fromUtf8(source), QString::fromUtf8(translation));
    QJsonObject contexts;
    contexts.insert(QString::fromUtf8(context), entries);
    return QJsonDocument(contexts).toJson(QJsonDocument::Compact);
}

QString writeSmokeCatalog(const QTemporaryDir &directory, const QByteArray &xml)
{
    const QString path = directory.filePath(QStringLiteral("catalog.ts"));
    QFile file(path);
    if (file.open(QIODevice::WriteOnly)) {
        file.write(xml);
        file.close();
    }
    return path;
}

} // namespace

static int countModelFamily(ModelFamily family)
{
	return static_cast<int>(ModelRegistry::versionsFor(family).size());
}

static QStringList modelVersionIds(ModelFamily family, ModelSurface surface)
{
	QStringList ids;
	const auto versions = ModelRegistry::versionsFor(family, surface);
	for (const ModelVersion *version : versions)
		ids.append(version->id);
	ids.sort();
	return ids;
}

static int countPresetKind(const QVector<PresetEntry> &presets, const QString &kind)
{
	int count = 0;
	for (const PresetEntry &preset : presets) {
		if (preset.kind == kind)
			++count;
	}
	return count;
}

class SmokeTest : public QObject {
	Q_OBJECT
private slots:
	void initTestCase() {
		// Keep the shared OmegaMorph settings store and the translation cache
		// out of the developer's real configuration.
		clearOmegaMorphSettings();
		removeTranslationCaches();
	}
	void cleanupTestCase() {
		clearOmegaMorphSettings();
		removeTranslationCaches();
	}

	void registry_counts_and_families() {
		const auto entries = ModelRegistry::versions();
		QCOMPARE(entries.size(), std::size_t{12});
		QCOMPARE(countModelFamily(ModelFamily::Lucy), 6);
		QCOMPARE(countModelFamily(ModelFamily::Restyle), 2);
		QCOMPARE(countModelFamily(ModelFamily::TryOn), 4);
	}
	void registry_required_versions() {
		QCOMPARE(modelVersionIds(ModelFamily::Lucy, ModelSurface::Realtime),
		         QStringList({ QStringLiteral("lucy-2.1"), QStringLiteral("lucy-2.5"),
		                       QStringLiteral("lucy-2.6") }));
		QCOMPARE(modelVersionIds(ModelFamily::TryOn, ModelSurface::Realtime),
		         QStringList({ QStringLiteral("lucy-vton-3.5"), QStringLiteral("lucy-vton-3.6") }));
		QCOMPARE(modelVersionIds(ModelFamily::Restyle, ModelSurface::Realtime),
		         QStringList({ QStringLiteral("lucy-restyle-2") }));
	}
	void registry_keys_unique_and_surfaces_valid() {
		const auto entries = ModelRegistry::versions();
		QSet<QString> keys;
		for (const ModelVersion &version : entries) {
			QVERIFY(!version.id.isEmpty());
			QVERIFY(!version.key.isEmpty());
			QVERIFY(version.surface == ModelSurface::Realtime
			        || version.surface == ModelSurface::Batch);
			QCOMPARE(version.creditRates.size(), 1);
			const ModelCreditRate &rate = version.creditRates.front();
			QVERIFY(rate.standardCreditsPerSecond > 0);
			if (rate.fastCreditsPerSecond)
				QVERIFY(*rate.fastCreditsPerSecond >= rate.standardCreditsPerSecond);
			keys.insert(version.key);
		}
		QCOMPARE(keys.size(), static_cast<int>(entries.size()));
	}
	void registry_batch_mirrors_realtime_versions() {
		for (const ModelFamily family : { ModelFamily::Lucy, ModelFamily::TryOn }) {
			QCOMPARE(modelVersionIds(family, ModelSurface::Batch),
			         modelVersionIds(family, ModelSurface::Realtime));
		}
		QCOMPARE(modelVersionIds(ModelFamily::Restyle, ModelSurface::Batch),
		         QStringList({ QStringLiteral("lucy-restyle-2") }));
	}

	void presets_total_builtin_count() {
		QCOMPARE(builtInPresets().size(), 51);
	}
	void presets_per_kind_counts() {
		const auto presets = builtInPresets();
		QCOMPARE(countPresetKind(presets, QStringLiteral("restyle")), 21);
		QCOMPARE(countPresetKind(presets, QStringLiteral("short")), 11);
		QCOMPARE(countPresetKind(presets, QStringLiteral("character")), 15);
		QCOMPARE(countPresetKind(presets, QStringLiteral("garment")), 4);
	}
	void presets_have_identity_and_prompts() {
		const auto presets = builtInPresets();
		QSet<QString> ids;
		for (const PresetEntry &preset : presets) {
			QVERIFY(!preset.id.isEmpty());
			QVERIFY(!preset.name.trimmed().isEmpty());
			QVERIFY(!preset.prompt.trimmed().isEmpty());
			QCOMPARE(preset.source, QStringLiteral("builtin"));
			QCOMPARE(preset.syncState, QStringLiteral("builtin"));
			ids.insert(preset.id);
		}
		QCOMPARE(ids.size(), presets.size());
	}

	void parent_deletes_children() {
		auto *parent = new QObject;
		auto *childA = new QObject(parent);
		auto *childB = new QObject(parent);
		QPointer<QObject> ptrA(childA);
		QPointer<QObject> ptrB(childB);
		QVERIFY(!ptrA.isNull());
		delete parent;
		QVERIFY(ptrA.isNull());
		QVERIFY(ptrB.isNull());
	}
	void qpointer_nullifies_on_delete() {
		auto *object = new QObject;
		QPointer<QObject> ptr(object);
		QCOMPARE(ptr.data(), object);
		delete object;
		QVERIFY(ptr.isNull());
	}
	void delete_later_runs_in_event_loop() {
		auto *object = new QObject;
		QPointer<QObject> ptr(object);
		object->deleteLater();
		QVERIFY(!ptr.isNull());
		QTRY_VERIFY(ptr.isNull());
	}

	void support_ticket_is_invokable() {
		const int index = ApiClient::staticMetaObject.indexOfMethod("createSupportTicket(QString,QString)");
		QVERIFY(index >= 0);
		QCOMPARE(ApiClient::staticMetaObject.method(index).methodType(), QMetaMethod::Method);
	}
	void support_ticket_validation_is_reported_asynchronously() {
		ApiClient client;
		quint64 finishedOperation = 0;
		ApiResult finishedResult;
		QObject::connect(&client, &ApiClient::requestFinished, &client,
		                 [&](quint64 operationId, const ApiResult &result) {
			                 finishedOperation = operationId;
			                 finishedResult = result;
		                 });
		const quint64 operation = client.createSupportTicket(QStringLiteral(" "), QStringLiteral("message"));
		QVERIFY(operation != 0);
		QVERIFY(finishedOperation == 0);
		QTRY_VERIFY(finishedOperation != 0);
		QCOMPARE(finishedOperation, operation);
		QVERIFY(!finishedResult.ok);
		QVERIFY(finishedResult.failure == ApiResult::Failure::Validation);
		QCOMPARE(finishedResult.code, QStringLiteral("invalid_argument"));
		QVERIFY(!finishedResult.message.isEmpty());
	}
	void screen_methods_are_invokable() {
		for (const char *signature : {
			"fetchCurrentUser()", "exportAccount()", "deleteAccount()",
			"fetchCharacters()", "fetchCharacter(QString)",
			"createCharacter(QString,QString,QString)",
			"updateCharacter(QString,QVariantMap)", "deleteCharacter(QString)",
			"fetchCreditsBalance()", "fetchCreditLedger()", "fetchLedger()",
			"fetchKeyStatus(QString)", "lookupKey(QString)",
			"fetchLicenseStatus(QString)", "lookupLicenseKey(QString)"
		}) {
			const int index = ApiClient::staticMetaObject.indexOfMethod(signature);
			QVERIFY2(index >= 0, signature);
			QCOMPARE(ApiClient::staticMetaObject.method(index).methodType(), QMetaMethod::Method);
		}
	}
	void result_fields_are_gadget_properties() {
		const QMetaObject *metaObject = QMetaType::fromType<ApiResult>().metaObject();
		QVERIFY(metaObject);
		ApiResult result;
		result.ok = true;
		result.message = QStringLiteral("local");
		result.serverMessage = QStringLiteral("server");
		const QVariant variant = QVariant::fromValue(result);
		for (const char *name : {"ok", "message", "serverMessage"}) {
			const int index = metaObject->indexOfProperty(name);
			QVERIFY(index >= 0);
			const QString propertyName = QString::fromLatin1(name);
			const QVariant expected = propertyName == QStringLiteral("ok") ? QVariant(result.ok)
				: propertyName == QStringLiteral("message") ? QVariant(result.message) : QVariant(result.serverMessage);
			QCOMPARE(metaObject->property(index).readOnGadget(variant.constData()), expected);
		}
	}
	void result_payload_fields_are_gadget_properties() {
		const QMetaObject *metaObject = QMetaType::fromType<ApiResult>().metaObject();
		QVERIFY(metaObject);
		ApiResult result;
		result.cancelled = true;
		result.stale = true;
		result.httpStatus = 402;
		result.retryAfterSeconds = 7;
		result.code = QStringLiteral("payment_required");
		result.data = {{QStringLiteral("status"), QStringLiteral("pending")}};
		result.items = {QStringLiteral("entry")};
		const QVariant variant = QVariant::fromValue(result);
		for (const char *name : {"cancelled", "stale", "httpStatus", "retryAfterSeconds", "code", "data", "items"}) {
			const int index = metaObject->indexOfProperty(name);
			QVERIFY(index >= 0);
			const QString propertyName = QString::fromLatin1(name);
			QVariant expected;
			if (propertyName == QStringLiteral("cancelled")) expected = result.cancelled;
			else if (propertyName == QStringLiteral("stale")) expected = result.stale;
			else if (propertyName == QStringLiteral("httpStatus")) expected = result.httpStatus;
			else if (propertyName == QStringLiteral("retryAfterSeconds")) expected = result.retryAfterSeconds;
			else if (propertyName == QStringLiteral("code")) expected = result.code;
			else if (propertyName == QStringLiteral("data")) expected = result.data;
			else expected = result.items;
			QCOMPARE(metaObject->property(index).readOnGadget(variant.constData()), expected);
		}
	}

	void upload_inspection_is_side_effect_free() {
		MediaController controller;
		QTemporaryDir temporary;
		QVERIFY(temporary.isValid());
		QFile video(temporary.filePath(QStringLiteral("input.mp4")));
		QVERIFY(video.open(QIODevice::WriteOnly));
		QCOMPARE(video.write("test"), 4);
		video.close();
		QVERIFY(video.error() == QFileDevice::NoError);
		const QVariantMap valid = controller.inspectUpload(QUrl::fromLocalFile(video.fileName()));
		QVERIFY(valid.value(QStringLiteral("valid")).toBool());
		QCOMPARE(valid.value(QStringLiteral("fileName")).toString(), QStringLiteral("input.mp4"));
		QCOMPARE(valid.value(QStringLiteral("bytes")).toLongLong(), 4);
		QCOMPARE(controller.source(), MediaController::Source::None);

		QFile text(temporary.filePath(QStringLiteral("input.txt")));
		QVERIFY(text.open(QIODevice::WriteOnly));
		QCOMPARE(text.write("test"), 4);
		text.close();
		QVERIFY(text.error() == QFileDevice::NoError);
		const QVariantMap wrongType = controller.inspectUpload(QUrl::fromLocalFile(text.fileName()));
		QVERIFY(!wrongType.value(QStringLiteral("valid")).toBool());
		QCOMPARE(wrongType.value(QStringLiteral("code")).toString(), QStringLiteral("source_type"));

		QFile empty(temporary.filePath(QStringLiteral("empty.mp4")));
		QVERIFY(empty.open(QIODevice::WriteOnly));
		empty.close();
		QVERIFY(empty.error() == QFileDevice::NoError);
		const QVariantMap emptyResult = controller.inspectUpload(QUrl::fromLocalFile(empty.fileName()));
		QVERIFY(!emptyResult.value(QStringLiteral("valid")).toBool());
		QCOMPARE(emptyResult.value(QStringLiteral("code")).toString(), QStringLiteral("source_empty_file"));
		QCOMPARE(controller.source(), MediaController::Source::None);
	}

	// --- Stage 4 localization: locale persistence and translation service ---

	void locale_settings_selection_is_not_overwritten_by_the_displayed_language() {
		clearOmegaMorphSettings();
		Settings settings;
		LocaleController controller(nullptr);
		controller.setSettings(&settings);
		QCOMPARE(settings.language(), QStringLiteral("en"));

		settings.setLanguage(QStringLiteral("fr"));
		// The stored selection must survive while its translations load: the
		// language that is currently displayed must not overwrite it.
		QCOMPARE(settings.language(), QStringLiteral("fr"));
		QCOMPARE(controller.language(), QStringLiteral("en"));
	}

	void locale_stored_preference_survives_attach_and_english_choice_is_persisted() {
		clearOmegaMorphSettings();
		{
			QSettings store(omegaMorphSettingsStore(), omegaMorphSettingsStore());
			store.setValue(QStringLiteral("ui/language"), QStringLiteral("fr"));
			store.sync();
		}
		Settings settings;
		QCOMPARE(settings.language(), QStringLiteral("fr"));

		LocaleController controller(nullptr);
		controller.setSettings(&settings);
		// Attaching the settings must not drop a stored preference that is
		// still being applied.
		QCOMPARE(settings.language(), QStringLiteral("fr"));

		controller.setLanguage(QStringLiteral("en"));
		// An explicit English selection has to be stored for the next start.
		QCOMPARE(settings.language(), QStringLiteral("en"));
	}

	void locale_failed_translation_settle_preserves_stored_selection() {
		clearOmegaMorphSettings();
		Settings settings;
		LocaleController controller(nullptr);
		controller.setSettings(&settings);
		settings.setLanguage(QStringLiteral("fr"));
		QCOMPARE(controller.language(), QStringLiteral("en"));
		QCOMPARE(settings.language(), QStringLiteral("fr"));

		emit controller.isTranslatingChanged();
		QTRY_COMPARE(settings.language(), QStringLiteral("fr"));
		QCOMPARE(controller.language(), QStringLiteral("en"));
	}

	void locale_controller_stays_in_english_until_translations_are_ready() {
		clearOmegaMorphSettings();
		Settings settings;
		LocaleController controller(nullptr);
		controller.setSettings(&settings);
		QCOMPARE(controller.language(), QStringLiteral("en"));
		QVERIFY(!controller.isTranslating());

		settings.setLanguage(QStringLiteral("de"));
		// A language is never displayed before its translations are installed.
		QCOMPARE(controller.language(), QStringLiteral("en"));
	}

	void i18n_whitespace_sources_are_translated_exactly() {
		QTemporaryDir directory;
		QVERIFY(directory.isValid());
		const QString catalog = writeSmokeCatalog(directory,
			"<?xml version=\"1.0\" encoding=\"utf-8\"?><TS version=\"2.1\">"
			"<context><name>SmokeCtx</name>"
			"<message><source> employees</source></message>"
			"<message><source>Save </source></message>"
			"</context></TS>");
		writeTranslationCache(QStringLiteral("de"),
			translationCachePayload("SmokeCtx", " employees", " Mitarbeiter"));

		I18nManager manager(nullptr, QStringLiteral("OmegaMorphI18nSmoke"), catalog);
		QCOMPARE(manager.catalogSize(), 2);
		manager.setLanguage(QStringLiteral("de"));
		QCOMPARE(manager.language(), QStringLiteral("de"));
		QVERIFY(!manager.isTranslating());
		QCOMPARE(QCoreApplication::translate("SmokeCtx", " employees"), QStringLiteral(" Mitarbeiter"));
		// A source that the cache does not contain keeps its English text.
		QCOMPARE(QCoreApplication::translate("SmokeCtx", "Save "), QStringLiteral("Save "));
		// English stays available and removes the installed translator.
		manager.setLanguage(QStringLiteral("en"));
		QCOMPARE(QCoreApplication::translate("SmokeCtx", " employees"), QStringLiteral(" employees"));
		removeTranslationCaches();
	}

	void i18n_unusable_caches_are_rejected_and_usable_ones_are_applied() {
		QTemporaryDir directory;
		QVERIFY(directory.isValid());
		// An empty catalog keeps this check offline: a rejected cache must not
		// start a download, a usable cache must still be applied.
		const QString catalog = writeSmokeCatalog(directory,
			"<?xml version=\"1.0\" encoding=\"utf-8\"?><TS version=\"2.1\"></TS>");

		const QList<QByteArray> unusable = {
			QByteArrayLiteral("{}"),
			QByteArrayLiteral("{\"SmokeCtx\": \"not-an-object\"}"),
			QByteArrayLiteral("{\"SmokeCtx\": {\"Save \": \"\"}}"),
			QByteArrayLiteral("{\"SmokeCtx\": {\"Save \": 5}}"),
			QByteArrayLiteral("{\"SmokeCtx\": {\"Save \":"),
			QByteArrayLiteral("1234"),
		};
		for (const QByteArray &payload : unusable) {
			writeTranslationCache(QStringLiteral("de"), payload);
			I18nManager manager(nullptr, QStringLiteral("OmegaMorphI18nSmoke"), catalog);
			manager.setLanguage(QStringLiteral("de"));
			QVERIFY2(manager.language() == QLatin1String("en"), payload.constData());
			QVERIFY(!manager.isTranslating());
		}

		writeTranslationCache(QStringLiteral("de"),
			translationCachePayload("SmokeCtx", "Save ", "Speichern "));
		I18nManager manager(nullptr, QStringLiteral("OmegaMorphI18nSmoke"), catalog);
		manager.setLanguage(QStringLiteral("de"));
		QCOMPARE(manager.language(), QStringLiteral("de"));
		QCOMPARE(QCoreApplication::translate("SmokeCtx", "Save "), QStringLiteral("Speichern "));
		manager.setLanguage(QStringLiteral("en"));
		removeTranslationCaches();
	}
};

int main(int argc, char **argv) {
	// Keep the localization tests away from the real user configuration and
	// the real translation cache.
	QStandardPaths::setTestModeEnabled(true);
	QGuiApplication app(argc, argv);
	QCoreApplication::setOrganizationName(QStringLiteral("OmegaMorph"));
	QCoreApplication::setApplicationName(QStringLiteral("OmegaMorph"));
	SmokeTest test;
	return QTest::qExec(&test, argc, argv);
}
#include "smoke.moc"
