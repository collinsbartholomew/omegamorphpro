#pragma once

#include <QObject>
#include <QSettings>
#include <QString>
#include <QVariant>
#include <QVariantMap>

class Settings final : public QObject
{
    Q_OBJECT
    Q_DISABLE_COPY(Settings)

    Q_PROPERTY(QString appName READ appName CONSTANT)
    Q_PROPERTY(QString organizationName READ organizationName CONSTANT)
    Q_PROPERTY(QString appVersion READ appVersion CONSTANT)
    Q_PROPERTY(QString productId READ productId CONSTANT)
    Q_PROPERTY(QString apiBaseUrl READ apiBaseUrl WRITE setApiBaseUrl NOTIFY apiBaseUrlChanged)
    Q_PROPERTY(bool apiUrlReadOnly READ apiUrlReadOnly NOTIFY apiBaseUrlChanged)
    Q_PROPERTY(bool configurationValid READ configurationValid NOTIFY configurationChanged)
    Q_PROPERTY(QString configurationError READ configurationError NOTIFY configurationChanged)
    Q_PROPERTY(QVariantMap features READ features NOTIFY featuresChanged)
    Q_PROPERTY(QVariantMap capabilities READ capabilities CONSTANT)
    Q_PROPERTY(bool rtcEnabled READ rtcEnabled CONSTANT)
    Q_PROPERTY(bool desktop READ isDesktopPlatform CONSTANT)
    Q_PROPERTY(bool mobile READ isMobilePlatform CONSTANT)
    Q_PROPERTY(QString defaultModel READ defaultModel WRITE setDefaultModel NOTIFY defaultModelChanged)
    Q_PROPERTY(QString language READ language WRITE setLanguage NOTIFY languageChanged)
    Q_PROPERTY(bool startWithCamera READ startWithCamera WRITE setStartWithCamera NOTIFY startWithCameraChanged)
    Q_PROPERTY(bool mirrorCamera READ mirrorCamera WRITE setMirrorCamera NOTIFY mirrorCameraChanged)
    Q_PROPERTY(bool autoRecord READ autoRecord WRITE setAutoRecord NOTIFY autoRecordChanged)
    Q_PROPERTY(int streamPort READ streamPort WRITE setStreamPort NOTIFY streamPortChanged)
    Q_PROPERTY(bool productNotifications READ productNotifications WRITE setProductNotifications NOTIFY productNotificationsChanged)
    Q_PROPERTY(bool desktopNotifications READ desktopNotifications WRITE setDesktopNotifications NOTIFY desktopNotificationsChanged)
    Q_PROPERTY(bool onboardingDone READ onboardingDone WRITE setOnboardingDone NOTIFY onboardingDoneChanged)
    Q_PROPERTY(QString recordingExtension READ recordingExtension WRITE setRecordingExtension NOTIFY recordingExtensionChanged)
    Q_PROPERTY(QString recordingQuality READ recordingQuality WRITE setRecordingQuality NOTIFY recordingQualityChanged)

public:
    explicit Settings(QObject *parent = nullptr);
    ~Settings() override = default;

    static QString appName();
    static QString organizationName();
    static QString appVersion();
    QString productId() const;

    static QString normalizeApiBaseUrl(const QString &raw);
    static bool isValidApiBaseUrl(const QString &raw);
    static QString normalizeProductId(const QString &raw);
    static bool isValidProductId(const QString &raw);
    static QString buildApiBaseUrl();
    static QString buildProductId();
    static bool envApiUrlOverrideActive();

    QString apiBaseUrl() const;
    bool apiUrlReadOnly() const;
    void setApiBaseUrl(const QString &url);
    Q_INVOKABLE bool trySetApiBaseUrl(const QString &url);
    Q_INVOKABLE bool resetApiBaseUrl();
    bool configurationValid() const;
    QString configurationError() const;

    QVariantMap features() const;
    void applyBootstrapFeatures(const QVariantMap &features);
    Q_INVOKABLE bool hasFeature(const QString &name) const;

    QVariantMap capabilities() const;
    // Deterministic platform-shape profile used to keep this map aligned with
    // PlatformServices without claiming that a mobile runtime was exercised.
    static QVariantMap capabilityProfile(bool desktop, bool mobile, bool systemBrowser,
                                         bool clipboard, bool revealFiles);
    Q_INVOKABLE bool hasCapability(const QString &name) const;
    Q_INVOKABLE QString capabilityUnavailableReason(const QString &name) const;
    static bool rtcEnabled();
    static bool isDesktopPlatform();
    static bool isMobilePlatform();

    QString defaultModel() const;
    void setDefaultModel(const QString &model);
    void setServerDefaultModel(const QString &model);

    QString language() const;
    void setLanguage(const QString &language);
    bool startWithCamera() const;
    void setStartWithCamera(bool enabled);
    bool mirrorCamera() const;
    void setMirrorCamera(bool enabled);
    bool autoRecord() const;
    void setAutoRecord(bool enabled);
    int streamPort() const;
    void setStreamPort(int port);
    bool productNotifications() const;
    void setProductNotifications(bool enabled);
    bool desktopNotifications() const;
    void setDesktopNotifications(bool enabled);
    bool onboardingDone() const;
    void setOnboardingDone(bool done);
    QString recordingExtension() const;
    void setRecordingExtension(const QString &extension);
    QString recordingQuality() const;
    void setRecordingQuality(const QString &quality);

    Q_INVOKABLE QVariant value(const QString &key, const QVariant &defaultValue = {}) const;
    Q_INVOKABLE bool setValue(const QString &key, const QVariant &value);

signals:
    void apiBaseUrlChanged();
    void configurationChanged();
    void featuresChanged();
    void defaultModelChanged();
    void languageChanged();
    void startWithCameraChanged();
    void mirrorCameraChanged();
    void autoRecordChanged();
    void streamPortChanged();
    void productNotificationsChanged();
    void desktopNotificationsChanged();
    void onboardingDoneChanged();
    void recordingExtensionChanged();
    void recordingQualityChanged();
    void settingChanged(const QString &key);
    void configChanged();

private:
    static bool isValidModelId(const QString &model);
    static bool isValidLanguage(const QString &language);
    static bool isGenericKeyAllowed(const QString &key);
    static bool readBool(const QSettings &settings, const QString &key, bool fallback);
    bool writeValue(const QString &key, const QVariant &value);
    // Rebuilds the QSettings handle. A failed sync() leaves a sticky error
    // status on the handle that never clears even after storage recovers, so
    // the handle is replaced to unblock subsequent writes.
    void reloadSettings();

    std::unique_ptr<QSettings> m_settings;
    bool m_storageRecoveryNeeded = false;
    QString m_serverDefaultModel;
    QVariantMap m_features;
};
