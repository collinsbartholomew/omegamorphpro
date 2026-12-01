#pragma once

#include "I18nManager.h"

#include <QPointer>

class Settings;

class LocaleController final : public I18nManager
{
    Q_OBJECT
    Q_DISABLE_COPY(LocaleController)
    Q_PROPERTY(QString language READ language WRITE setLanguage NOTIFY languageChanged)

public:
    explicit LocaleController(QQmlEngine *engine, QObject *parent = nullptr);
    ~LocaleController() override = default;

    Q_INVOKABLE void setLanguage(const QString &language);
    void setSettings(Settings *settings);

private:
    void applyLanguage(const QString &language);
    void handleLanguageChanged();
    void handleSettingsLanguageChanged();
    void handleTranslationStateChanged();
    QString normalizedLanguageCode(const QString &language) const;
    void updateSettingsLanguage(const QString &language);

    QPointer<QQmlEngine> m_engine;
    QPointer<Settings> m_settings;
    QString m_requestedLanguage;
    bool m_syncingSettings = false;
};
