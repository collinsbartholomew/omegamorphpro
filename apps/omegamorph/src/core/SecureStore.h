#pragma once

#include <QByteArray>
#include <QString>

class SecureStore
{
public:
    enum class ReadStatus {
        Ok,
        NotFound,
        InvalidKey,
        Unavailable,
        Corrupt
    };

    static bool write(const QString &key, const QString &value);
    static QString read(const QString &key, ReadStatus *status = nullptr);
    static QString read(const QString &key, bool *ok);
    static bool remove(const QString &key);
    static bool contains(const QString &key);

    // These describe compiled-in capability and the preferred backend; they
    // do not probe a keyring or guarantee access at runtime. The
    // authenticated file vault absorbs a native outage only where it is
    // compiled (Windows DPAPI, or non-Windows targets with OpenSSL);
    // keychain-only builds have no vault, so an outage fails through the
    // operation return value and ReadStatus, which always report an
    // individual access.
    //
    // Desktop-Unix libsecret forwarding is compiled only when the integrator
    // supplies OMEGAMORPH_HAVE_LIBSECRET and links libsecret; it is never
    // inferred from host packages or reported on Android/Apple targets.
    // Android Keystore JNI forwarding is not implemented: Android honestly
    // reports only its OpenSSL vault (or "unavailable") and is not OS-backed.
    static bool isOsBacked();
    static bool isAvailable();
    static QString backendName();

private:
    struct NativeResult {
        bool supported = false;
        bool ok = false;
        bool found = false;
        bool corrupt = false;
        QString value;
    };

    static NativeResult nativeWrite(const QString &key, const QString &value);
    static NativeResult nativeRead(const QString &key);
    static NativeResult nativeRemove(const QString &key);
    static QString filePath(const QString &key);
    static bool fileWrite(const QString &key, const QString &value);
    static QString fileRead(const QString &key, ReadStatus *status);
    static bool fileRemove(const QString &key);
    static QByteArray protect(const QByteArray &plain, const QByteArray &context);
    static QByteArray unprotect(const QByteArray &blob, const QByteArray &context,
                                ReadStatus *status);
};
