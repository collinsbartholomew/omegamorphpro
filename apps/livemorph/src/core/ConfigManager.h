#pragma once

#include <QObject>
#include <QString>
#include <QVariant>
#include <QSettings>

class ConfigManager : public QObject
{
    Q_OBJECT
    // NOTE: no `language` property here — the interface language is owned
    // solely by I18nManager (which reads/writes the same `ui/language` key and
    // drives the translator). A second writer here desynced persisted state
    // from the live UI.
    Q_PROPERTY(bool startWithCamera READ startWithCamera WRITE setStartWithCamera NOTIFY startWithCameraChanged)
    Q_PROPERTY(bool mirrorCamera READ mirrorCamera WRITE setMirrorCamera NOTIFY mirrorCameraChanged)
    Q_PROPERTY(int streamPort READ streamPort WRITE setStreamPort NOTIFY streamPortChanged)
    Q_PROPERTY(bool autoRecord READ autoRecord WRITE setAutoRecord NOTIFY autoRecordChanged)
    Q_PROPERTY(bool onboardingDone READ onboardingDone WRITE setOnboardingDone NOTIFY onboardingDoneChanged)
    Q_PROPERTY(bool workshopCollapsed READ workshopCollapsed WRITE setWorkshopCollapsed NOTIFY workshopCollapsedChanged)
    Q_PROPERTY(bool promptBarVisible READ promptBarVisible WRITE setPromptBarVisible NOTIFY promptBarVisibleChanged)
    Q_PROPERTY(bool compactChrome READ compactChrome WRITE setCompactChrome NOTIFY compactChromeChanged)
    Q_PROPERTY(QString whatsNewSeenVersion READ whatsNewSeenVersion WRITE setWhatsNewSeenVersion NOTIFY whatsNewSeenVersionChanged)
    Q_PROPERTY(QString defaultModel READ defaultModel WRITE setDefaultModel NOTIFY defaultModelChanged)
    Q_PROPERTY(QString apiBaseUrl READ apiBaseUrl WRITE setApiBaseUrl NOTIFY apiBaseUrlChanged)
    Q_PROPERTY(bool showBuiltinCharacters READ showBuiltinCharacters WRITE setShowBuiltinCharacters NOTIFY showBuiltinCharactersChanged)
    Q_PROPERTY(bool showCameraBeforeSwap READ showCameraBeforeSwap WRITE setShowCameraBeforeSwap NOTIFY showCameraBeforeSwapChanged)
    Q_PROPERTY(bool productNotifications READ productNotifications WRITE setProductNotifications NOTIFY productNotificationsChanged)
    Q_PROPERTY(bool desktopNotifications READ desktopNotifications WRITE setDesktopNotifications NOTIFY desktopNotificationsChanged)
    Q_PROPERTY(bool identityLockDefault READ identityLockDefault WRITE setIdentityLockDefault NOTIFY identityLockDefaultChanged)
    Q_PROPERTY(QString recordingExtension READ recordingExtension WRITE setRecordingExtension NOTIFY recordingExtensionChanged)
    Q_PROPERTY(bool uploadConsentShown READ uploadConsentShown WRITE setUploadConsentShown NOTIFY uploadConsentShownChanged)
    Q_PROPERTY(QString pipVisibility READ pipVisibility WRITE setPipVisibility NOTIFY pipVisibilityChanged)
    Q_PROPERTY(QString recordingQuality READ recordingQuality WRITE setRecordingQuality NOTIFY recordingQualityChanged)
    Q_PROPERTY(bool directDecartMode READ directDecartMode NOTIFY directDecartModeChanged)
    Q_PROPERTY(bool hasCustomDecartKey READ hasCustomDecartKey NOTIFY customDecartKeyChanged)
    // Fixed mask/status only. The permanent key is deliberately not a
    // Q_PROPERTY or Q_INVOKABLE getter and can never be read back through QML.
    Q_PROPERTY(QString customDecartKeyStatus READ customDecartKeyStatus NOTIFY customDecartKeyChanged)

public:
    explicit ConfigManager(QObject *parent = nullptr);

    bool startWithCamera() const;
    void setStartWithCamera(bool v);

    bool mirrorCamera() const;
    void setMirrorCamera(bool v);

    int streamPort() const;
    void setStreamPort(int port);

    bool autoRecord() const;
    void setAutoRecord(bool v);

    bool onboardingDone() const;
    void setOnboardingDone(bool v);

    bool workshopCollapsed() const;
    void setWorkshopCollapsed(bool v);

    bool promptBarVisible() const;
    void setPromptBarVisible(bool v);

    bool compactChrome() const;
    void setCompactChrome(bool v);

    QString whatsNewSeenVersion() const;
    void setWhatsNewSeenVersion(const QString &v);

    QString defaultModel() const;
    void setDefaultModel(const QString &m);
    /// Non-persisted model advertised by the backend bootstrap (decart.default_model).
    /// Used only when the user never chose a model explicitly.
    void setServerDefaultModel(const QString &m);
    QString apiBaseUrl() const;
    void setApiBaseUrl(const QString &u);
    /// True when LIVEMORPH_API_URL is set to a value that survives the same
    /// normalization as apiBaseUrl() — a set-but-invalid value must NOT count
    /// as an override (single source of truth for the env check).
    static bool envApiUrlOverrideActive();
    static QString normalizeApiBaseUrl(const QString &raw);
    /// Raw LIVEMORPH_TURN_URLS value (validated downstream by GstRtcPeer's
    /// ICE-URI check before it reaches webrtcbin).
    static QByteArray turnUrlsEnv();

    bool showBuiltinCharacters() const;
    void setShowBuiltinCharacters(bool v);
    bool showCameraBeforeSwap() const;
    void setShowCameraBeforeSwap(bool v);
    bool productNotifications() const;
    bool desktopNotifications() const;
    void setDesktopNotifications(bool v);
    void setProductNotifications(bool v);
    bool identityLockDefault() const;
    void setIdentityLockDefault(bool v);
    QString recordingExtension() const;
    void setRecordingExtension(const QString &ext);
    bool uploadConsentShown() const;
    void setUploadConsentShown(bool v);
    QString pipVisibility() const;
    void setPipVisibility(const QString &v);
    QString recordingQuality() const;
    void setRecordingQuality(const QString &q);

    bool directDecartMode() const;
    bool hasCustomDecartKey() const;
    QString customDecartKeyStatus() const;
    Q_INVOKABLE bool setDirectDecartMode(bool enabled);
    Q_INVOKABLE bool saveCustomDecartKey(const QString &key);
    Q_INVOKABLE bool clearCustomDecartKey();

    Q_INVOKABLE QVariant value(const QString &key, const QVariant &defaultValue = {}) const;
    Q_INVOKABLE void setValue(const QString &key, const QVariant &value);

signals:
    void startWithCameraChanged();
    void mirrorCameraChanged();
    void streamPortChanged();
    void autoRecordChanged();
    void onboardingDoneChanged();
    void workshopCollapsedChanged();
    void promptBarVisibleChanged();
    void compactChromeChanged();
    void whatsNewSeenVersionChanged();
    void defaultModelChanged();
    void apiBaseUrlChanged();
    void showBuiltinCharactersChanged();
    void showCameraBeforeSwapChanged();
    void productNotificationsChanged();
    void desktopNotificationsChanged();
    void identityLockDefaultChanged();
    void recordingExtensionChanged();
    void uploadConsentShownChanged();
    void pipVisibilityChanged();
    void recordingQualityChanged();
    void directDecartModeChanged();
    void customDecartKeyChanged();
    void configChanged();

private:
    // C++-only credential handoff to SessionManager. Keeping this out of the
    // meta-object is intentional: QML receives hasCustomDecartKey() and a fixed
    // mask, never the permanent secret.
    QString customDecartKeyForSession() const;
    friend class SessionManager;

    QSettings m_settings;
    QString m_serverDefaultModel;
};
