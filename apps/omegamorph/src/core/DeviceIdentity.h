#pragma once

#include <QString>

#ifndef OMEGAMORPH_APP_VERSION
#ifdef OMEGAMORPH_VERSION
#define OMEGAMORPH_APP_VERSION OMEGAMORPH_VERSION
#else
#define OMEGAMORPH_APP_VERSION "1.0.0"
#endif
#endif

class DeviceIdentity final
{
public:
    DeviceIdentity() = delete;

    inline static const QString APP_VERSION = QStringLiteral(OMEGAMORPH_APP_VERSION);

    static QString appName();
    static QString organizationName();
    static QString deviceId();
    static QString appVersion();
    static QString platform();
    static QString userAgent();
};
