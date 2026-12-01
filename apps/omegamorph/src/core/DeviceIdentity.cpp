#include "DeviceIdentity.h"

#include "SecureStore.h"

#include <QCoreApplication>
#include <QCryptographicHash>
#include <QSettings>
#include <QSysInfo>
#include <QUuid>

namespace {
QString canonicalUuid(const QString &value)
{
    const QUuid uuid = QUuid::fromString(value.trimmed());
    return uuid.isNull() ? QString() : uuid.toString(QUuid::WithoutBraces).toLower();
}

// Keep reads and writes in the application scope; an organization-scope value
// from a different OmegaMorph build must never satisfy an identity lookup.
void configureAppScope(QSettings &settings)
{
    settings.setFallbacksEnabled(false);
}

QString persistedDeviceId()
{
    const QString secureId = canonicalUuid(SecureStore::read(QStringLiteral("device_id")));
    QSettings settings(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
    configureAppScope(settings);
    const QString settingsId = canonicalUuid(settings.value(QStringLiteral("identity/deviceId")).toString());
    if (!secureId.isEmpty()) {
        if (settingsId != secureId) {
            settings.setValue(QStringLiteral("identity/deviceId"), secureId);
            settings.sync();
        }
        return secureId;
    }
    if (!settingsId.isEmpty()) {
        SecureStore::write(QStringLiteral("device_id"), settingsId);
        return settingsId;
    }
    return {};
}

QString createDeviceId()
{
    const QString existing = persistedDeviceId();
    if (!existing.isEmpty())
        return existing;

    const QString generated = QUuid::createUuid().toString(QUuid::WithoutBraces).toLower();
    SecureStore::write(QStringLiteral("device_id"), generated);
    QSettings settings(QStringLiteral("OmegaMorph"), QStringLiteral("OmegaMorph"));
    configureAppScope(settings);
    settings.setValue(QStringLiteral("identity/deviceId"), generated);
    settings.sync();
    const QString persisted = canonicalUuid(settings.value(QStringLiteral("identity/deviceId")).toString());
    return persisted.isEmpty() ? persistedDeviceId() : persisted;
}

QString sanitizedVersion(QString value)
{
    value = value.trimmed();
    for (QChar &character : value) {
        const bool allowed = character.isLetterOrNumber()
            || character == QLatin1Char('.') || character == QLatin1Char('_')
            || character == QLatin1Char('-') || character == QLatin1Char('+');
        if (!allowed || character.unicode() > 127)
            character = QLatin1Char('-');
    }
    value.truncate(64);
    return value.isEmpty() ? QStringLiteral("0.0.0") : value;
}

QString sanitizedUserAgentComponent(QString value, qsizetype maximumSize)
{
    for (QChar &character : value) {
        if (character.unicode() < 32 || character.unicode() > 126
            || character == QLatin1Char('(') || character == QLatin1Char(')')
            || character == QLatin1Char(';') || character == QLatin1Char('\\')) {
            character = QLatin1Char('-');
        }
    }
    value = value.simplified();
    value.truncate(maximumSize);
    return value.isEmpty() ? QStringLiteral("unknown") : value;
}
}

QString DeviceIdentity::appName()
{
    return QStringLiteral("OmegaMorph");
}

QString DeviceIdentity::organizationName()
{
    return QStringLiteral("OmegaMorph");
}

QString DeviceIdentity::deviceId()
{
    static const QString identity = [] {
        const QByteArray machineId = QSysInfo::machineUniqueId().trimmed();
        if (machineId.size() >= 8 && machineId.size() <= 4096) {
            return QString::fromLatin1(QCryptographicHash::hash(
                QByteArrayLiteral("OmegaMorph/device-v1:") + machineId,
                QCryptographicHash::Sha256).toHex());
        }

        const QString persisted = createDeviceId();
        if (!persisted.isEmpty())
            return persisted;

        return QUuid::createUuid().toString(QUuid::WithoutBraces).toLower();
    }();
    return identity;
}

QString DeviceIdentity::appVersion()
{
    const QString applicationVersion = QCoreApplication::applicationVersion();
    return sanitizedVersion(applicationVersion.isEmpty() ? APP_VERSION : applicationVersion);
}

QString DeviceIdentity::platform()
{
#if defined(Q_OS_ANDROID)
    return QStringLiteral("android");
#elif defined(Q_OS_IOS)
    return QStringLiteral("ios");
#elif defined(Q_OS_WIN)
    return QStringLiteral("windows");
#elif defined(Q_OS_MACOS)
    return QStringLiteral("macos");
#elif defined(Q_OS_OPENBSD)
    return QStringLiteral("openbsd");
#elif defined(Q_OS_LINUX)
    return QStringLiteral("linux");
#elif defined(Q_OS_UNIX)
    return QStringLiteral("unix");
#else
    return QStringLiteral("unknown");
#endif
}

QString DeviceIdentity::userAgent()
{
    return QStringLiteral("OmegaMorph/%1 (%2; %3)")
        .arg(appVersion(),
             sanitizedUserAgentComponent(QSysInfo::prettyProductName(), 96),
             sanitizedUserAgentComponent(QSysInfo::currentCpuArchitecture(), 32));
}
