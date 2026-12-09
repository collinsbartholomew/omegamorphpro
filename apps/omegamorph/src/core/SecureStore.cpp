#include "SecureStore.h"

#include <QCryptographicHash>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QMutex>
#include <QMutexLocker>
#include <QSaveFile>
#include <QStandardPaths>

#include <cerrno>
#include <limits>
#include <utility>

#if defined(Q_OS_WIN)
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <wincrypt.h>
#pragma comment(lib, "Crypt32.lib")
#endif

#if defined(Q_OS_MACOS) || defined(Q_OS_IOS)
#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#endif

#if defined(Q_OS_UNIX)
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#endif

#if defined(OMEGAMORPH_HAVE_OPENSSL)
#include <openssl/evp.h>
#include <openssl/rand.h>
#endif

// libsecret is a desktop-Unix backend only. In particular, defining its
// discovery macro for an Android or Apple target must not claim a backend that
// was not forwarded for that platform.
#if defined(OMEGAMORPH_HAVE_LIBSECRET) && defined(Q_OS_UNIX) \
    && !defined(Q_OS_ANDROID) && !defined(Q_OS_MACOS) && !defined(Q_OS_IOS)
#define OMEGAMORPH_SECURESTORE_USE_LIBSECRET 1
// Qt's `signals` macro collides with a GLib introspection field. Limit the
// workaround to the native header instead of disabling Qt keywords globally.
#pragma push_macro("signals")
#undef signals
#include <libsecret/secret.h>
#pragma pop_macro("signals")
#include <string.h>
#endif

namespace {
constexpr qsizetype kMaximumValueBytes = 256 * 1024;
#if defined(Q_OS_MACOS) || defined(Q_OS_IOS) || defined(OMEGAMORPH_SECURESTORE_USE_LIBSECRET)
constexpr char kService[] = "com.omegamorph.credentials";
#endif
constexpr char kVaultMagic[] = "OMV1";

constexpr bool fileBackendCompiled()
{
#if defined(Q_OS_WIN) || defined(OMEGAMORPH_HAVE_OPENSSL)
    return true;
#else
    return false;
#endif
}

bool validKey(const QString &key)
{
    if (key.isEmpty() || key.size() > 256 || key != key.trimmed())
        return false;
    for (const QChar character : key) {
        if (character.isNull() || character.unicode() < 32 || character.unicode() == 127)
            return false;
    }
    const QByteArray encoded = key.toUtf8();
    return QString::fromUtf8(encoded) == key;
}

void clearMemory(void *memory, qsizetype size)
{
    if (!memory || size <= 0)
        return;
#if defined(Q_OS_WIN)
    SecureZeroMemory(memory, static_cast<SIZE_T>(size));
#else
    // Do not let the compiler optimize destruction-time clearing away. This
    // portable fallback also works on platforms without explicit_bzero().
    volatile unsigned char *bytes = static_cast<volatile unsigned char *>(memory);
    for (qsizetype index = 0; index < size; ++index)
        bytes[index] = 0;
#endif
}

void clearBytes(QByteArray &value)
{
    // constData() is intentional: data() can detach a shared QByteArray and
    // leave the original secret allocation untouched. SecureStore uses deep
    // copies for its key cache, so wiping the actual allocation is safe and
    // also clears any remaining capacity that may contain an older value.
    const qsizetype allocated = value.capacity();
    if (allocated > 0)
        clearMemory(const_cast<char *>(value.constData()), allocated);
    value.clear();
}

QString vaultDirectory()
{
    const QString base = QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation);
    return base.isEmpty() ? QString() : QDir(base).filePath(QStringLiteral("secure"));
}

bool ensureVaultDirectory()
{
    const QString path = vaultDirectory();
    if (path.isEmpty() || !QDir().mkpath(path))
        return false;
    const QFileInfo info(path);
    if (!info.isDir() || info.isSymLink())
        return false;
#if defined(Q_OS_UNIX)
    if (::chmod(QFile::encodeName(path).constData(), S_IRWXU) != 0)
        return false;
#endif
    return true;
}

#if !defined(Q_OS_WIN) && defined(OMEGAMORPH_HAVE_OPENSSL)
QByteArray copyBytes(const QByteArray &source)
{
    return source.isEmpty() ? QByteArray() : QByteArray(source.constData(), source.size());
}

QByteArray randomBytes(qsizetype size)
{
    if (size <= 0 || size > std::numeric_limits<int>::max())
        return {};
    QByteArray output(size, Qt::Uninitialized);
    if (RAND_bytes(reinterpret_cast<unsigned char *>(output.data()), static_cast<int>(size)) == 1)
        return output;
    // A CSPRNG failure must not silently create a predictable install key.
    clearBytes(output);
    return {};
}

struct MasterKeyCache {
    QMutex mutex;
    QByteArray key;
    QString path;

    ~MasterKeyCache()
    {
        clearBytes(key);
    }
};

#if defined(Q_OS_UNIX)
bool validateCachedMasterKeyFile(const QString &path)
{
    // A cached key must not bypass permission repair after the first read.
    // Open with O_NOFOLLOW and validate the descriptor before chmod so this
    // path cannot accidentally change permissions through a replaced symlink.
    const int descriptor = ::open(QFile::encodeName(path).constData(), O_RDWR | O_NOFOLLOW);
    if (descriptor < 0)
        return false;
    struct stat metadata {};
    const bool valid = ::fstat(descriptor, &metadata) == 0 && S_ISREG(metadata.st_mode)
        && metadata.st_uid == ::geteuid() && metadata.st_size == 32
        && ::fchmod(descriptor, S_IRUSR | S_IWUSR) == 0;
    ::close(descriptor);
    return valid;
}
#endif

QByteArray masterKey()
{
    static MasterKeyCache cache;
    QMutexLocker locker(&cache.mutex);
    if (!ensureVaultDirectory())
        return {};
    const QString path = QDir(vaultDirectory()).filePath(QStringLiteral("install.key"));
    if (cache.key.size() == 32 && cache.path == path) {
#if defined(Q_OS_UNIX)
        if (validateCachedMasterKeyFile(path))
            return copyBytes(cache.key);
#else
        return copyBytes(cache.key);
#endif
    }
    clearBytes(cache.key);
    cache.path.clear();
#if defined(Q_OS_UNIX)
    const int flags = O_RDWR | O_NOFOLLOW;
    int descriptor = ::open(QFile::encodeName(path).constData(), flags);
    if (descriptor < 0 && errno == ENOENT) {
        descriptor = ::open(QFile::encodeName(path).constData(),
                            O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW, S_IRUSR | S_IWUSR);
        const bool createdNew = descriptor >= 0;
        if (descriptor < 0 && errno == EEXIST)
            descriptor = ::open(QFile::encodeName(path).constData(), flags);
        if (createdNew) {
            QByteArray generated = randomBytes(32);
            qsizetype written = 0;
            while (written < generated.size()) {
                const ssize_t result = ::write(descriptor, generated.constData() + written,
                                               static_cast<size_t>(generated.size() - written));
                if (result < 0 && errno == EINTR)
                    continue;
                if (result <= 0)
                    break;
                written += result;
            }
            bool complete = generated.size() == 32 && written == generated.size();
            if (complete) {
                int syncResult = 0;
                do {
                    syncResult = ::fsync(descriptor);
                } while (syncResult != 0 && errno == EINTR);
                complete = syncResult == 0;
            }
            clearBytes(generated);
            ::close(descriptor);
            if (!complete) {
                QFile::remove(path);
                return {};
            }
            descriptor = ::open(QFile::encodeName(path).constData(), flags);
        }
    }
    if (descriptor < 0)
        return {};
    struct stat metadata {};
    if (::fstat(descriptor, &metadata) != 0 || !S_ISREG(metadata.st_mode)
        || metadata.st_uid != ::geteuid()) {
        ::close(descriptor);
        return {};
    }
    if (::fchmod(descriptor, S_IRUSR | S_IWUSR) != 0) {
        ::close(descriptor);
        return {};
    }
    QByteArray key(32, Qt::Uninitialized);
    qsizetype received = 0;
    while (received < key.size()) {
        const ssize_t result = ::read(descriptor, key.data() + received,
                                      static_cast<size_t>(key.size() - received));
        if (result < 0 && errno == EINTR)
            continue;
        if (result <= 0)
            break;
        received += result;
    }
    char extra = 0;
    ssize_t extraBytes = 0;
    do {
        extraBytes = ::read(descriptor, &extra, 1);
    } while (extraBytes < 0 && errno == EINTR);
    ::close(descriptor);
    if (received != 32 || extraBytes != 0) {
        clearBytes(key);
        return {};
    }
    cache.key = copyBytes(key);
    cache.path = path;
    clearBytes(key);
    return copyBytes(cache.key);
#else
    QFile file(path);
    if (!file.exists()) {
        QByteArray generated = randomBytes(32);
        QSaveFile creation(path);
        creation.setPermissions(QFileDevice::ReadOwner | QFileDevice::WriteOwner);
        const bool created = generated.size() == 32 && creation.open(QIODevice::WriteOnly)
            && creation.write(generated) == generated.size() && creation.commit();
        clearBytes(generated);
        if (!created)
            return {};
    }
    if (!file.open(QIODevice::ReadOnly))
        return {};
    file.setPermissions(QFileDevice::ReadOwner | QFileDevice::WriteOwner);
    QByteArray key = file.size() == 32 ? file.read(33) : QByteArray();
    if (key.size() != 32) {
        clearBytes(key);
        return {};
    }
    cache.key = copyBytes(key);
    cache.path = path;
    clearBytes(key);
    return copyBytes(cache.key);
#endif
}

QByteArray derivedKey(const QByteArray &context)
{
    QByteArray seed = masterKey();
    if (seed.size() != 32) {
        clearBytes(seed);
        return {};
    }
    QByteArray input;
    input.reserve(seed.size() + context.size()
                  + static_cast<qsizetype>(sizeof("OmegaMorph/vault/v1/") - 1));
    input.append(seed);
    clearBytes(seed);
    input.append("OmegaMorph/vault/v1/");
    input.append(context);
    QByteArray key = QCryptographicHash::hash(input, QCryptographicHash::Sha256);
    clearBytes(input);
    for (int round = 0; round < 8192; ++round) {
        QByteArray next = QCryptographicHash::hash(key, QCryptographicHash::Sha256);
        clearBytes(key);
        key = std::move(next);
    }
    return key;
}
#endif

void setStatus(SecureStore::ReadStatus *status, SecureStore::ReadStatus value)
{
    if (status)
        *status = value;
}

#if defined(Q_OS_MACOS) || defined(Q_OS_IOS)
CFMutableDictionaryRef nativeQuery(const QString &key)
{
    CFMutableDictionaryRef query = CFDictionaryCreateMutable(kCFAllocatorDefault, 0,
        &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    if (!query)
        return nullptr;
    CFStringRef service = CFStringCreateWithCString(kCFAllocatorDefault, kService, kCFStringEncodingUTF8);
    const QByteArray accountBytes = key.toUtf8();
    CFStringRef account = CFStringCreateWithCString(kCFAllocatorDefault, accountBytes.constData(), kCFStringEncodingUTF8);
    if (!service || !account) {
        if (service)
            CFRelease(service);
        if (account)
            CFRelease(account);
        CFRelease(query);
        return nullptr;
    }
    CFDictionarySetValue(query, kSecClass, kSecClassGenericPassword);
    CFDictionarySetValue(query, kSecAttrService, service);
    CFDictionarySetValue(query, kSecAttrAccount, account);
    CFRelease(service);
    CFRelease(account);
    return query;
}
#endif
}

QByteArray SecureStore::protect(const QByteArray &plain, const QByteArray &context)
{
    if (plain.size() > kMaximumValueBytes)
        return {};
#if defined(Q_OS_WIN)
    Q_UNUSED(context);
    QByteArray input = plain;
    DATA_BLOB source {};
    source.pbData = reinterpret_cast<BYTE *>(input.data());
    source.cbData = static_cast<DWORD>(source.pbData ? input.size() : 0);
    DATA_BLOB encrypted {};
    const BOOL ok = CryptProtectData(&source, L"OmegaMorph", nullptr, nullptr, nullptr,
                                     CRYPTPROTECT_UI_FORBIDDEN, &encrypted);
    clearBytes(input);
    if (!ok) {
        if (encrypted.pbData) {
            clearMemory(encrypted.pbData, static_cast<qsizetype>(encrypted.cbData));
            LocalFree(encrypted.pbData);
        }
        return {};
    }
    QByteArray result(kVaultMagic, 4);
    result.append(reinterpret_cast<const char *>(encrypted.pbData), static_cast<qsizetype>(encrypted.cbData));
    clearMemory(encrypted.pbData, static_cast<qsizetype>(encrypted.cbData));
    LocalFree(encrypted.pbData);
    return result;
#elif defined(OMEGAMORPH_HAVE_OPENSSL)
    QByteArray key = derivedKey(context);
    if (key.size() != 32) {
        clearBytes(key);
        return {};
    }
    QByteArray nonce = randomBytes(12);
    if (nonce.size() != 12) {
        clearBytes(key);
        clearBytes(nonce);
        return {};
    }
    EVP_CIPHER_CTX *cipher = EVP_CIPHER_CTX_new();
    if (!cipher) {
        clearBytes(key);
        clearBytes(nonce);
        return {};
    }
    QByteArray encrypted(plain.size() + 1, Qt::Uninitialized);
    QByteArray tag(16, Qt::Uninitialized);
    int length = 0;
    int total = 0;
    bool ok = EVP_EncryptInit_ex(cipher, EVP_aes_256_gcm(), nullptr,
                                 reinterpret_cast<const unsigned char *>(key.constData()),
                                 reinterpret_cast<const unsigned char *>(nonce.constData())) == 1;
    if (ok && !context.isEmpty())
        ok = EVP_EncryptUpdate(cipher, nullptr, &length,
                               reinterpret_cast<const unsigned char *>(context.constData()),
                               static_cast<int>(context.size())) == 1;
    if (ok && !plain.isEmpty())
        ok = EVP_EncryptUpdate(cipher, reinterpret_cast<unsigned char *>(encrypted.data()), &length,
                               reinterpret_cast<const unsigned char *>(plain.constData()),
                               static_cast<int>(plain.size())) == 1;
    if (ok) {
        total = length;
        ok = EVP_EncryptFinal_ex(cipher, reinterpret_cast<unsigned char *>(encrypted.data()) + total, &length) == 1;
        total += length;
    }
    if (ok)
        ok = EVP_CIPHER_CTX_ctrl(cipher, EVP_CTRL_GCM_GET_TAG, 16, tag.data()) == 1;
    EVP_CIPHER_CTX_free(cipher);
    clearBytes(key);
    if (!ok) {
        clearBytes(encrypted);
        return {};
    }
    encrypted.truncate(total);
    QByteArray result(kVaultMagic, 4);
    result.append(nonce);
    result.append(encrypted);
    result.append(tag);
    clearBytes(encrypted);
    clearBytes(nonce);
    clearBytes(tag);
    return result;
#else
    Q_UNUSED(plain);
    Q_UNUSED(context);
    return {};
#endif
}

QByteArray SecureStore::unprotect(const QByteArray &blob, const QByteArray &context,
                                  ReadStatus *status)
{
    setStatus(status, ReadStatus::Unavailable);
    if (blob.size() < 4 || !blob.startsWith(kVaultMagic)) {
        setStatus(status, ReadStatus::Corrupt);
        return {};
    }
#if defined(Q_OS_WIN)
    Q_UNUSED(context);
    QByteArray input = blob.mid(4);
    if (input.size() > kMaximumValueBytes + 4096) {
        clearBytes(input);
        setStatus(status, ReadStatus::Corrupt);
        return {};
    }
    DATA_BLOB source {};
    source.pbData = reinterpret_cast<BYTE *>(input.data());
    source.cbData = static_cast<DWORD>(input.size());
    DATA_BLOB decrypted {};
    const BOOL decryptedOk = CryptUnprotectData(&source, nullptr, nullptr, nullptr, nullptr,
                                                CRYPTPROTECT_UI_FORBIDDEN, &decrypted);
    const DWORD error = decryptedOk ? ERROR_SUCCESS : GetLastError();
    clearBytes(input);
    if (!decryptedOk) {
        // Bad authenticated data is corrupt; access, profile, and OS crypto
        // failures are potentially transient and must not destroy a session.
        setStatus(status, error == ERROR_INVALID_DATA ? ReadStatus::Corrupt
                                                     : ReadStatus::Unavailable);
        return {};
    }
    if (decrypted.cbData > static_cast<DWORD>(kMaximumValueBytes)
        || (decrypted.cbData > 0 && !decrypted.pbData)) {
        clearMemory(decrypted.pbData, static_cast<qsizetype>(decrypted.cbData));
        if (decrypted.pbData)
            LocalFree(decrypted.pbData);
        setStatus(status, ReadStatus::Corrupt);
        return {};
    }
    QByteArray plain;
    if (decrypted.cbData > 0)
        plain = QByteArray(reinterpret_cast<const char *>(decrypted.pbData),
                           static_cast<qsizetype>(decrypted.cbData));
    clearMemory(decrypted.pbData, static_cast<qsizetype>(decrypted.cbData));
    if (decrypted.pbData)
        LocalFree(decrypted.pbData);
    setStatus(status, ReadStatus::Ok);
    return plain;
#elif defined(OMEGAMORPH_HAVE_OPENSSL)
    if (blob.size() < 32 || blob.size() > kMaximumValueBytes + 32) {
        setStatus(status, ReadStatus::Corrupt);
        return {};
    }
    QByteArray key = derivedKey(context);
    if (key.size() != 32) {
        clearBytes(key);
        return {};
    }
    const QByteArray nonce = blob.mid(4, 12);
    const QByteArray encrypted = blob.mid(16, blob.size() - 32);
    QByteArray tag = blob.right(16);
    EVP_CIPHER_CTX *cipher = EVP_CIPHER_CTX_new();
    if (!cipher) {
        clearBytes(key);
        clearBytes(tag);
        return {};
    }
    QByteArray plain(encrypted.size() + 1, Qt::Uninitialized);
    int length = 0;
    int total = 0;
    bool valid = EVP_DecryptInit_ex(cipher, EVP_aes_256_gcm(), nullptr,
                                    reinterpret_cast<const unsigned char *>(key.constData()),
                                    reinterpret_cast<const unsigned char *>(nonce.constData())) == 1;
    if (valid && !context.isEmpty())
        valid = EVP_DecryptUpdate(cipher, nullptr, &length,
                                  reinterpret_cast<const unsigned char *>(context.constData()),
                                  static_cast<int>(context.size())) == 1;
    if (valid && !encrypted.isEmpty())
        valid = EVP_DecryptUpdate(cipher, reinterpret_cast<unsigned char *>(plain.data()), &length,
                                  reinterpret_cast<const unsigned char *>(encrypted.constData()),
                                  static_cast<int>(encrypted.size())) == 1;
    if (valid) {
        total = length;
        valid = EVP_CIPHER_CTX_ctrl(cipher, EVP_CTRL_GCM_SET_TAG, 16, tag.data()) == 1;
    }
    bool authenticationChecked = false;
    if (valid) {
        authenticationChecked = true;
        valid = EVP_DecryptFinal_ex(cipher, reinterpret_cast<unsigned char *>(plain.data()) + total,
                                    &length) == 1;
        if (valid)
            total += length;
    }
    EVP_CIPHER_CTX_free(cipher);
    clearBytes(key);
    clearBytes(tag);
    if (!valid) {
        clearBytes(plain);
        setStatus(status, authenticationChecked ? ReadStatus::Corrupt
                                                : ReadStatus::Unavailable);
        return {};
    }
    plain.truncate(total);
    setStatus(status, ReadStatus::Ok);
    return plain;
#else
    Q_UNUSED(context);
    return {};
#endif
}

SecureStore::NativeResult SecureStore::nativeWrite(const QString &key, const QString &value)
{
    NativeResult result;
#if defined(Q_OS_MACOS) || defined(Q_OS_IOS)
    result.supported = true;
    CFMutableDictionaryRef query = nativeQuery(key);
    if (!query)
        return result;

    // Keychain values are length-delimited, so embedded NUL characters are
    // safe here. Mutable data lets us clear our plaintext CF copy as well.
    QByteArray bytes = value.toUtf8();
    CFMutableDataRef data = CFDataCreateMutable(kCFAllocatorDefault, bytes.size());
    if (data)
        CFDataAppendBytes(data, reinterpret_cast<const UInt8 *>(bytes.constData()), bytes.size());
    clearBytes(bytes);
    if (!data) {
        CFRelease(query);
        return result;
    }

    CFMutableDictionaryRef update = CFDictionaryCreateMutable(kCFAllocatorDefault, 0,
        &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    if (!update) {
        clearMemory(CFDataGetMutableBytePtr(data), static_cast<qsizetype>(CFDataGetLength(data)));
        CFRelease(data);
        CFRelease(query);
        return result;
    }
    CFDictionarySetValue(update, kSecValueData, data);
    CFDictionarySetValue(update, kSecAttrAccessible, kSecAttrAccessibleWhenUnlockedThisDeviceOnly);
    OSStatus status = SecItemUpdate(query, update);
    if (status == errSecItemNotFound) {
        CFDictionarySetValue(query, kSecValueData, data);
        CFDictionarySetValue(query, kSecAttrAccessible, kSecAttrAccessibleWhenUnlockedThisDeviceOnly);
        status = SecItemAdd(query, nullptr);
    }
    result.ok = status == errSecSuccess;
    result.found = result.ok;
    clearMemory(CFDataGetMutableBytePtr(data), static_cast<qsizetype>(CFDataGetLength(data)));
    CFRelease(update);
    CFRelease(data);
    CFRelease(query);
#elif defined(OMEGAMORPH_SECURESTORE_USE_LIBSECRET)
    result.supported = true;
    // libsecret's simple password API is NUL-terminated. Preserve embedded
    // NULs through the authenticated file vault instead of truncating them.
    if (value.contains(QChar()))
        return result;

    static const SecretSchema schema = {
        kService, SECRET_SCHEMA_NONE,
        {{"account", SECRET_SCHEMA_ATTRIBUTE_STRING}, {nullptr, SECRET_SCHEMA_ATTRIBUTE_STRING}},
        0, nullptr, nullptr, nullptr, nullptr, nullptr, nullptr, nullptr
    };
    GError *error = nullptr;
    const QByteArray account = key.toUtf8();
    QByteArray secret = value.toUtf8();
    result.ok = secret_password_store_sync(&schema, SECRET_COLLECTION_DEFAULT, "OmegaMorph credential",
        secret.constData(), nullptr, &error, "account", account.constData(), nullptr) != 0;
    result.found = result.ok;
    clearBytes(secret);
    if (error)
        g_error_free(error);
#else
    Q_UNUSED(key);
    Q_UNUSED(value);
#endif
    return result;
}

SecureStore::NativeResult SecureStore::nativeRead(const QString &key)
{
    NativeResult result;
#if defined(Q_OS_MACOS) || defined(Q_OS_IOS)
    result.supported = true;
    CFMutableDictionaryRef query = nativeQuery(key);
    if (!query)
        return result;
    CFDictionarySetValue(query, kSecReturnData, kCFBooleanTrue);
    CFDictionarySetValue(query, kSecMatchLimit, kSecMatchLimitOne);
    CFTypeRef item = nullptr;
    const OSStatus status = SecItemCopyMatching(query, &item);
    result.ok = status == errSecSuccess || status == errSecItemNotFound;
    result.found = status == errSecSuccess && item;
    if (status == errSecSuccess && !item)
        result.ok = false;
    if (result.found) {
        CFDataRef data = static_cast<CFDataRef>(item);
        const qsizetype size = static_cast<qsizetype>(CFDataGetLength(data));
        const UInt8 *nativeBytes = CFDataGetBytePtr(data);
        if (size < 0 || size > kMaximumValueBytes || (size > 0 && !nativeBytes)) {
            result.corrupt = true;
        } else {
            QByteArray bytes;
            if (size > 0)
                bytes = QByteArray(reinterpret_cast<const char *>(nativeBytes), size);
            const QString decoded = QString::fromUtf8(bytes);
            QByteArray verification = decoded.toUtf8();
            if (verification == bytes)
                result.value = decoded;
            else
                result.corrupt = true;
            clearBytes(verification);
            clearBytes(bytes);
        }
        // SecItemCopyMatching returns an owned, dynamically populated data
        // object. Scrub that copy before releasing it; the Keychain retains
        // its own protected representation.
        if (nativeBytes && size > 0)
            clearMemory(const_cast<UInt8 *>(nativeBytes), size);
    }
    if (item)
        CFRelease(item);
    CFRelease(query);
#elif defined(OMEGAMORPH_SECURESTORE_USE_LIBSECRET)
    result.supported = true;
    static const SecretSchema schema = {
        kService, SECRET_SCHEMA_NONE,
        {{"account", SECRET_SCHEMA_ATTRIBUTE_STRING}, {nullptr, SECRET_SCHEMA_ATTRIBUTE_STRING}},
        0, nullptr, nullptr, nullptr, nullptr, nullptr, nullptr, nullptr
    };
    GError *error = nullptr;
    const QByteArray account = key.toUtf8();
    gchar *secret = secret_password_lookup_sync(&schema, nullptr, &error,
                                                "account", account.constData(), nullptr);
    result.ok = error == nullptr;
    result.found = secret != nullptr;
    if (secret) {
        const qsizetype size = static_cast<qsizetype>(
            strnlen(secret, static_cast<size_t>(kMaximumValueBytes) + 1));
        if (size > kMaximumValueBytes) {
            result.corrupt = true;
        } else {
            QByteArray bytes(secret, size);
            const QString decoded = QString::fromUtf8(bytes);
            QByteArray verification = decoded.toUtf8();
            if (verification == bytes)
                result.value = decoded;
            else
                result.corrupt = true;
            clearBytes(verification);
            clearBytes(bytes);
        }
        secret_password_wipe(secret);
        secret_password_free(secret);
    }
    if (error)
        g_error_free(error);
#else
    Q_UNUSED(key);
#endif
    return result;
}

SecureStore::NativeResult SecureStore::nativeRemove(const QString &key)
{
    NativeResult result;
#if defined(Q_OS_MACOS) || defined(Q_OS_IOS)
    result.supported = true;
    CFMutableDictionaryRef query = nativeQuery(key);
    if (!query)
        return result;
    const OSStatus status = SecItemDelete(query);
    result.ok = status == errSecSuccess || status == errSecItemNotFound;
    result.found = status == errSecSuccess;
    CFRelease(query);
#elif defined(OMEGAMORPH_SECURESTORE_USE_LIBSECRET)
    result.supported = true;
    static const SecretSchema schema = {
        kService, SECRET_SCHEMA_NONE,
        {{"account", SECRET_SCHEMA_ATTRIBUTE_STRING}, {nullptr, SECRET_SCHEMA_ATTRIBUTE_STRING}},
        0, nullptr, nullptr, nullptr, nullptr, nullptr, nullptr, nullptr
    };
    GError *error = nullptr;
    const QByteArray account = key.toUtf8();
    secret_password_clear_sync(&schema, nullptr, &error, "account", account.constData(), nullptr);
    result.ok = error == nullptr;
    if (error)
        g_error_free(error);
#else
    Q_UNUSED(key);
#endif
    return result;
}

QString SecureStore::filePath(const QString &key)
{
    if (!validKey(key) || !ensureVaultDirectory())
        return {};
    const QByteArray digest = QCryptographicHash::hash(key.toUtf8(), QCryptographicHash::Sha256).toHex();
    return QDir(vaultDirectory()).filePath(QString::fromLatin1(digest) + QStringLiteral(".vault"));
}

bool SecureStore::fileWrite(const QString &key, const QString &value)
{
    const QString path = filePath(key);
    if (path.isEmpty())
        return false;

    const QByteArray context = key.toUtf8();
    QByteArray plain = value.toUtf8();
    QByteArray encrypted = protect(plain, context);
    clearBytes(plain);
    if (encrypted.isEmpty())
        return false;
    QSaveFile file(path);
#if defined(Q_OS_UNIX)
    if (!file.setPermissions(QFileDevice::ReadOwner | QFileDevice::WriteOwner)) {
        clearBytes(encrypted);
        return false;
    }
#else
    file.setPermissions(QFileDevice::ReadOwner | QFileDevice::WriteOwner);
#endif
    if (!file.open(QIODevice::WriteOnly)) {
        clearBytes(encrypted);
        return false;
    }
    const bool ok = file.write(encrypted) == encrypted.size() && file.commit();
    clearBytes(encrypted);
    return ok;
}

QString SecureStore::fileRead(const QString &key, ReadStatus *status)
{
    const QString path = filePath(key);
    if (path.isEmpty()) {
        setStatus(status, validKey(key) ? ReadStatus::Unavailable : ReadStatus::InvalidKey);
        return {};
    }
    QFileInfo info(path);
    if (info.isSymLink()) {
        setStatus(status, ReadStatus::Corrupt);
        return {};
    }
    if (!info.exists()) {
        setStatus(status, ReadStatus::NotFound);
        return {};
    }
    if (!info.isFile() || info.size() > kMaximumValueBytes + 4096) {
        setStatus(status, ReadStatus::Corrupt);
        return {};
    }
    QFile file(path);
#if defined(Q_OS_UNIX)
    if (!file.setPermissions(QFileDevice::ReadOwner | QFileDevice::WriteOwner)) {
        setStatus(status, ReadStatus::Unavailable);
        return {};
    }
#else
    file.setPermissions(QFileDevice::ReadOwner | QFileDevice::WriteOwner);
#endif
    if (!file.open(QIODevice::ReadOnly)) {
        setStatus(status, ReadStatus::Unavailable);
        return {};
    }
    if (file.size() > kMaximumValueBytes + 4096) {
        setStatus(status, ReadStatus::Corrupt);
        return {};
    }
    const QByteArray encrypted = file.read(kMaximumValueBytes + 4097);
    if (file.error() != QFileDevice::NoError) {
        setStatus(status, ReadStatus::Unavailable);
        return {};
    }
    if (encrypted.size() > kMaximumValueBytes + 4096) {
        setStatus(status, ReadStatus::Corrupt);
        return {};
    }
    ReadStatus protectionStatus = ReadStatus::Unavailable;
    QByteArray plain = unprotect(encrypted, key.toUtf8(), &protectionStatus);
    if (protectionStatus != ReadStatus::Ok) {
        clearBytes(plain);
        setStatus(status, protectionStatus);
        return {};
    }
    const QString value = QString::fromUtf8(plain);
    QByteArray verification = value.toUtf8();
    const bool validUtf8 = verification == plain;
    clearBytes(verification);
    clearBytes(plain);
    if (!validUtf8) {
        setStatus(status, ReadStatus::Corrupt);
        return {};
    }
    setStatus(status, ReadStatus::Ok);
    return value;
}

bool SecureStore::fileRemove(const QString &key)
{
    const QString path = filePath(key);
    if (path.isEmpty())
        return false;
    const QFileInfo info(path);
    // exists() is false for a dangling symlink; do not report that path as
    // successfully removed.
    return (!info.exists() && !info.isSymLink()) || QFile::remove(path);
}

bool SecureStore::write(const QString &key, const QString &value)
{
    if (!validKey(key))
        return false;
    QByteArray encoded = value.toUtf8();
    const bool validValue = encoded.size() <= kMaximumValueBytes
        && QString::fromUtf8(encoded) == value;
    clearBytes(encoded);
    if (!validValue)
        return false;
    if (value.isEmpty())
        return remove(key);

#if !defined(Q_OS_WIN)
    const NativeResult native = nativeWrite(key, value);
    if (!fileBackendCompiled()) {
        // Native-only builds (including the normal macOS/iOS Keychain builds)
        // must not depend on an unused fallback directory. Without the
        // authenticated vault there is deliberately no outage fallback.
        return native.supported && native.ok;
    }
    if (native.supported && native.ok) {
        // A native rotation must not leave a stale fallback that read() would
        // prefer. If removal fails, align the fallback with the native value
        // and retry. If that also fails, report the incomplete rotation but
        // keep both copies for recovery; deleting the native item is not a
        // rollback because the previous native value may already be replaced.
        if (fileRemove(key))
            return true;
        if (fileWrite(key, value))
            return fileRemove(key);
        return false;
    }
    if (native.supported) {
        // The encrypted file is the durable fallback during a native outage.
        // Native cleanup is best-effort: read() gives a valid fallback file
        // precedence during recovery, so an unreachable old native value
        // cannot mask this rotation.
        if (!fileWrite(key, value))
            return false;
        nativeRemove(key);
        return true;
    }
#endif
    return fileWrite(key, value);
}

QString SecureStore::read(const QString &key, ReadStatus *status)
{
    if (!validKey(key)) {
        setStatus(status, ReadStatus::InvalidKey);
        return {};
    }

    NativeResult native;
#if !defined(Q_OS_WIN)
    native = nativeRead(key);
    if (!fileBackendCompiled()) {
        if (native.supported) {
            if (native.ok && native.found && !native.corrupt) {
                setStatus(status, ReadStatus::Ok);
                return native.value;
            }
            if (!native.ok)
                setStatus(status, ReadStatus::Unavailable);
            else if (native.corrupt)
                setStatus(status, ReadStatus::Corrupt);
            else
                setStatus(status, ReadStatus::NotFound);
        } else {
            setStatus(status, ReadStatus::Unavailable);
        }
        return {};
    }
#else
    Q_UNUSED(native);
#endif

    ReadStatus fileStatus = ReadStatus::Unavailable;
    const QString value = fileRead(key, &fileStatus);
#if !defined(Q_OS_WIN)
    if (fileStatus == ReadStatus::Ok) {
        setStatus(status, ReadStatus::Ok);
        if (native.supported && native.ok && !native.corrupt) {
            // A file written while the native backend was unavailable is the
            // newest successful write. Migrate it back without hiding it
            // behind a stale native credential.
            if (nativeWrite(key, value).ok)
                fileRemove(key);
        }
        return value;
    }
    if (native.supported && native.ok && native.found && !native.corrupt) {
        setStatus(status, ReadStatus::Ok);
        if (fileStatus == ReadStatus::Corrupt)
            fileRemove(key);
        return native.value;
    }
#else
    if (fileStatus == ReadStatus::Ok) {
        setStatus(status, ReadStatus::Ok);
        return value;
    }
#endif

#if !defined(Q_OS_WIN)
    if (fileStatus == ReadStatus::NotFound && native.supported) {
        if (!native.ok)
            setStatus(status, ReadStatus::Unavailable);
        else if (native.corrupt)
            setStatus(status, ReadStatus::Corrupt);
        else
            setStatus(status, ReadStatus::NotFound);
        return {};
    }
#endif
    if (fileStatus == ReadStatus::NotFound && !native.supported && !fileBackendCompiled())
        setStatus(status, ReadStatus::Unavailable);
    else
        setStatus(status, fileStatus);
    return {};
}

QString SecureStore::read(const QString &key, bool *ok)
{
    ReadStatus status = ReadStatus::Unavailable;
    const QString value = read(key, &status);
    if (ok)
        *ok = status == ReadStatus::Ok;
    return value;
}

bool SecureStore::remove(const QString &key)
{
    if (!validKey(key))
        return false;
    bool ok = true;
#if !defined(Q_OS_WIN)
    const NativeResult native = nativeRemove(key);
    if (native.supported)
        ok = native.ok;
    if (!fileBackendCompiled())
        return native.supported && native.ok;
#endif
    return fileRemove(key) && ok;
}

bool SecureStore::contains(const QString &key)
{
    ReadStatus status = ReadStatus::Unavailable;
    read(key, &status);
    return status == ReadStatus::Ok;
}

bool SecureStore::isOsBacked()
{
#if defined(Q_OS_WIN) || defined(Q_OS_MACOS) || defined(Q_OS_IOS) || defined(OMEGAMORPH_SECURESTORE_USE_LIBSECRET)
    return true;
#else
    return false;
#endif
}

bool SecureStore::isAvailable()
{
#if defined(Q_OS_WIN) || defined(Q_OS_MACOS) || defined(Q_OS_IOS) || defined(OMEGAMORPH_SECURESTORE_USE_LIBSECRET) || defined(OMEGAMORPH_HAVE_OPENSSL)
    return true;
#else
    return false;
#endif
}

QString SecureStore::backendName()
{
#if defined(Q_OS_WIN)
    return QStringLiteral("windows-dpapi");
#elif defined(Q_OS_MACOS) || defined(Q_OS_IOS)
    return QStringLiteral("keychain");
#elif defined(OMEGAMORPH_SECURESTORE_USE_LIBSECRET)
    return QStringLiteral("libsecret");
#elif defined(OMEGAMORPH_HAVE_OPENSSL)
    return QStringLiteral("aes-256-gcm-vault");
#else
    return QStringLiteral("unavailable");
#endif
}
