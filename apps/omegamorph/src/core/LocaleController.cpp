#include "LocaleController.h"
#include "Settings.h"

#include <QTimer>

LocaleController::LocaleController(QQmlEngine *engine, QObject *parent)
    : I18nManager(engine,
                  QStringLiteral("OmegaMorph"),
                  QStringLiteral(":/i18n/omegamorph_en.ts"),
                  parent)
    , m_engine(engine)
{
    connect(this, &I18nManager::languageChanged, this, &LocaleController::handleLanguageChanged);
    connect(this, &I18nManager::isTranslatingChanged, this,
            &LocaleController::handleTranslationStateChanged);

    QTimer::singleShot(0, this, [this] {
        if (m_settings || !m_engine)
            return;
        Settings *settings = m_engine->singletonInstance<Settings*>("OmegaMorph", "Config");
        if (settings)
            setSettings(settings);
    });
}

void LocaleController::setLanguage(const QString &language)
{
    const QString code = normalizedLanguageCode(language);
    m_requestedLanguage = code;
    applyLanguage(code);
}

void LocaleController::setSettings(Settings *settings)
{
    if (!settings || m_settings == settings)
        return;

    if (m_settings)
        disconnect(m_settings.data(), nullptr, this, nullptr);
    m_settings = settings;
    connect(settings, &Settings::languageChanged, this,
            &LocaleController::handleSettingsLanguageChanged);

    const QString committed = language();
    if (!m_requestedLanguage.isEmpty()) {
        // A selection is still in flight. Mirroring the committed language
        // here would overwrite that selection with the language that happens
        // to be displayed; the settle path no longer stores it either, so the
        // in-flight selection survives until it is installed or explicitly
        // replaced by the user.
        applyLanguage(m_requestedLanguage);
        return;
    }

    if (committed != QStringLiteral("en")) {
        updateSettingsLanguage(committed);
        return;
    }

    const QString requested = normalizedLanguageCode(settings->language());
    if (requested != QStringLiteral("en")) {
        // The stored selection has not been applied yet (its translations are
        // still missing). Keep it stored while it is being fetched instead of
        // replacing it with the currently displayed language.
        m_requestedLanguage = requested;
        applyLanguage(requested);
        return;
    }

    updateSettingsLanguage(QStringLiteral("en"));
}

void LocaleController::applyLanguage(const QString &language)
{
    I18nManager::setLanguage(language);
    if (language == this->language() && !isTranslating()) {
        m_requestedLanguage.clear();
        // The base class only stores a language when the committed value
        // changes. Re-selecting the language that is already displayed (for
        // example English chosen to cancel a pending download) has to be
        // stored as well, otherwise the choice is lost on the next start.
        updateSettingsLanguage(this->language());
    }
}

void LocaleController::handleLanguageChanged()
{
    const QString committed = language();
    updateSettingsLanguage(committed);
    m_requestedLanguage.clear();
}

void LocaleController::handleSettingsLanguageChanged()
{
    if (m_syncingSettings || !m_settings)
        return;

    const QString requested = normalizedLanguageCode(m_settings->language());
    m_requestedLanguage = requested;
    applyLanguage(requested);
    // Only mirror the committed language back when the request settled right
    // away. While the translations are still being fetched the stored
    // selection must stay untouched, otherwise it is replaced by the language
    // that is currently displayed.
    if (requested == language())
        updateSettingsLanguage(language());
}

void LocaleController::handleTranslationStateChanged()
{
    if (isTranslating())
        return;

    const QString requested = m_requestedLanguage;
    if (requested.isEmpty() || requested == language())
        return;

    QTimer::singleShot(0, this, [this, requested] {
        if (isTranslating() || m_requestedLanguage != requested || requested == language())
            return;
        m_requestedLanguage.clear();
    });
}

QString LocaleController::normalizedLanguageCode(const QString &language) const
{
    QString code = language.trimmed().toLower();
    if (code.contains(QLatin1Char('_')) || code.contains(QLatin1Char('-')))
        code = code.left(2);
    if (!availableLanguages().contains(code))
        code = QStringLiteral("en");
    return code;
}

void LocaleController::updateSettingsLanguage(const QString &language)
{
    if (!m_settings || m_settings->language() == language)
        return;

    m_syncingSettings = true;
    m_settings->setLanguage(language);
    m_syncingSettings = false;
}
