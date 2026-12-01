# LiveMorph i18n

LiveMorph uses an embedded English source catalog plus online, cached runtime translation. It does not load a set of pretranslated per-language `.qm` catalogs.

## Source catalog

- QML strings use `qsTr("...")`; C++ strings use `tr("...")`. Numerus forms use Qt's `qsTr("singular", "plural", n)` convention.
- `i18n/livemorph_en.ts` is the only checked-in translation source file. It is an English `lupdate` catalog, not a collection of translated languages.
- `qt_add_resources` embeds that XML file at `:/i18n/livemorph_en.ts`. `I18nManager` parses its context/source pairs at startup.
- When LinguistTools is available, `qt_add_translations` supplies the Qt translation build targets. Any generated English `.qm` output is not the mechanism used for non-English runtime lookup; the runtime path is the embedded `.ts` file plus the JSON cache described below.

After adding, removing, or changing translatable source text, run from `apps/livemorph`:

```bash
lupdate qml src -ts i18n/livemorph_en.ts -no-obsolete
```

The repository's manual `verify.sh` hygiene step generates a temporary catalog and compares its context/source pairs with `i18n/livemorph_en.ts`. Rebuilding embeds the updated catalog.

## Runtime flow

The implementation is in `apps/common/i18n/I18nManager.h` and `I18nManager.cpp`:

1. English is the source language. Selecting English removes the installed translator and calls `QQmlEngine::retranslate()`.
2. On the first non-English selection without a usable cache, `I18nManager` sends the unique English source strings to `https://clients5.google.com/translate_a/t` with asynchronous GET requests. This step requires network access.
3. Requests contain at most 15 source strings and are also bounded by a 6000-byte percent-encoded query budget. One batch is in flight at a time, with a 15-second transfer timeout. A failed batch is retried up to four times with 500 ms, 1 s, 2 s, and 4 s backoff; after the retry budget is exhausted, that batch is skipped.
4. Downloaded translations are expanded across the catalog's `(context, source)` pairs and written as JSON to `QStandardPaths::AppConfigLocation/translations/<lang>.json`. `QSaveFile` supplies the temporary-file/commit write path. If no strings were translated, the manager does not switch languages or write an empty replacement cache.
5. A cache is fresh for seven days based on its modification time. A fresh cache is loaded without contacting the translation endpoint. A stale cache is installed immediately when readable and refreshed in the background. Cache reads are capped at 4 MiB.
6. `JsonTranslator`, a `QTranslator` subclass defined in `I18nManager.h`, serves the JSON lookups by context and source. Numerus lookups choose the singular or plural source according to `n`; this is best-effort for languages with more than two CLDR plural forms. Translation values are sanitized before the translator is installed.
7. Installing a cache and changing language call `engine->retranslate()`. The application also explicitly refreshes C++-owned session status text on `languageChanged`.

Changing languages aborts the in-flight request for the previous selection. If neither a cache nor downloaded translations can be installed, the UI remains on its previous language; on an initial non-English selection that means English source text remains visible.

## Available language codes (20)

```text
en es fr de pt it nl pl sv tr ru uk ar hi id vi th zh ja ko
```

The manager normalizes locale tags to their two-letter code and falls back to English for unsupported codes. Display names come from `QLocale::nativeLanguageName()` with the language code appended.

There are no per-language `.ts` files to update and no `.qm` language files to package. Only the English `lupdate` catalog is embedded; translated text comes from the online flow and the user's JSON cache.
