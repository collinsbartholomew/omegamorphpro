#include "settings_securestore_integration.h"

#include <QCoreApplication>

#if defined(OMEGAMORPH_SECURESTORE_NATIVE_TEST_DOUBLE)
#if !defined(OMEGAMORPH_HAVE_LIBSECRET)
#error "The native test double exercises the libsecret forwarding branch"
#endif

#include <QHash>

#pragma push_macro("signals")
#undef signals
#include <libsecret/secret.h>
#pragma pop_macro("signals")

#include <cstdarg>
#include <cstring>

namespace {
QHash<QByteArray, QByteArray> nativeSecrets;
bool nativeOutage = false;

QByteArray accountAttribute(va_list arguments)
{
    while (const char *name = va_arg(arguments, const char *)) {
        const char *value = va_arg(arguments, const char *);
        if (!value)
            return {};
        if (std::strcmp(name, "account") == 0)
            return QByteArray(value);
    }
    return {};
}

void setNativeOutageError(GError **error)
{
    if (error && !*error) {
        g_set_error_literal(error, g_quark_from_static_string("OmegaMorphTestNativeOutage"),
                            1, "In-process native outage");
    }
}
}

void secureStoreTestNativeReset()
{
    for (auto iterator = nativeSecrets.begin(); iterator != nativeSecrets.end(); ++iterator)
        iterator.value().fill('\0');
    nativeSecrets.clear();
    nativeOutage = false;
}

void secureStoreTestNativeSetOutage(bool outage)
{
    nativeOutage = outage;
}

bool secureStoreTestNativeContains(const QString &key)
{
    return nativeSecrets.contains(key.toUtf8());
}

QString secureStoreTestNativeValue(const QString &key)
{
    return QString::fromUtf8(nativeSecrets.value(key.toUtf8()));
}

// Link-time doubles for the simple libsecret API used by SecureStore.cpp.
// They deliberately use only GLib allocation/error APIs, so the focused test
// binary does not load libsecret or contact the developer's secret service.
extern "C" gboolean secret_password_store_sync(const SecretSchema *, const gchar *,
    const gchar *, const gchar *password, GCancellable *, GError **error, ...)
{
    if (nativeOutage) {
        setNativeOutageError(error);
        return FALSE;
    }
    va_list arguments;
    va_start(arguments, error);
    const QByteArray account = accountAttribute(arguments);
    va_end(arguments);
    if (account.isEmpty() || !password)
        return FALSE;
    nativeSecrets.insert(account, QByteArray(password));
    return TRUE;
}

extern "C" gchar *secret_password_lookup_sync(const SecretSchema *, GCancellable *,
    GError **error, ...)
{
    if (nativeOutage) {
        setNativeOutageError(error);
        return nullptr;
    }
    va_list arguments;
    va_start(arguments, error);
    const QByteArray account = accountAttribute(arguments);
    va_end(arguments);
    const auto iterator = nativeSecrets.constFind(account);
    return iterator == nativeSecrets.cend() ? nullptr : g_strdup(iterator.value().constData());
}

extern "C" gboolean secret_password_clear_sync(const SecretSchema *, GCancellable *,
    GError **error, ...)
{
    if (nativeOutage) {
        setNativeOutageError(error);
        return FALSE;
    }
    va_list arguments;
    va_start(arguments, error);
    const QByteArray account = accountAttribute(arguments);
    va_end(arguments);
    const auto iterator = nativeSecrets.find(account);
    if (iterator == nativeSecrets.end())
        return FALSE;
    iterator.value().fill('\0');
    nativeSecrets.erase(iterator);
    return TRUE;
}

extern "C" void secret_password_wipe(gchar *password)
{
    if (!password)
        return;
    volatile char *bytes = reinterpret_cast<volatile char *>(password);
    for (qsizetype index = 0, size = static_cast<qsizetype>(std::strlen(password)); index < size; ++index)
        bytes[index] = 0;
}

extern "C" void secret_password_free(gchar *password)
{
    g_free(password);
}
#endif

int main(int argc, char **argv)
{
    QCoreApplication application(argc, argv);
    return runSettingsSecureStoreIntegrationTests(argc, argv);
}
