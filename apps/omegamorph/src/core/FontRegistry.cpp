#include "FontRegistry.h"

#include <QCoreApplication>
#include <QFile>
#include <QFontDatabase>
#include <QFontInfo>
#include <QGuiApplication>
#include <QMutex>
#include <QMutexLocker>
#include <QThread>
#include <QtGlobal>

#include <initializer_list>
#include <utility>

namespace {

const QString &requestedBodyFamily()
{
    static const QString value = QStringLiteral("Roobert");
    return value;
}

const QString &requestedMonoFamily()
{
    static const QString value = QStringLiteral("Fira Code Light");
    return value;
}

const QString &legacyMonoFamily()
{
    static const QString value = QStringLiteral("Fira Code");
    return value;
}

struct LoadResult {
    bool loaded = false;
    QString family;
};

struct RegistryState {
    QMutex mutex;
    bool attempted = false;
    bool embedded = false;
    QString body = requestedBodyFamily();
    QString mono = requestedMonoFamily();
};

RegistryState &registryState()
{
    static RegistryState value;
    return value;
}

void appendDistinct(QStringList &families, const QString &family)
{
    if (!family.isEmpty() && !families.contains(family, Qt::CaseInsensitive))
        families.append(family);
}

QStringList bodyFallbacks()
{
#if defined(Q_OS_ANDROID)
    return {QStringLiteral("Roboto"), QStringLiteral("Noto Sans"), QStringLiteral("Droid Sans")};
#elif defined(Q_OS_IOS) || defined(Q_OS_MACOS)
    return {QStringLiteral("Helvetica Neue"), QStringLiteral("Helvetica"), QStringLiteral("Arial")};
#elif defined(Q_OS_WINDOWS)
    return {QStringLiteral("Segoe UI"), QStringLiteral("Arial")};
#elif defined(Q_OS_OPENBSD) || defined(Q_OS_LINUX) || defined(Q_OS_UNIX)
    return {QStringLiteral("Noto Sans"), QStringLiteral("DejaVu Sans"), QStringLiteral("Liberation Sans"), QStringLiteral("Arial")};
#else
    return {QStringLiteral("Helvetica"), QStringLiteral("Arial")};
#endif
}

QStringList monoFallbacks()
{
#if defined(Q_OS_ANDROID)
    return {QStringLiteral("Roboto Mono"), QStringLiteral("Droid Sans Mono")};
#elif defined(Q_OS_IOS) || defined(Q_OS_MACOS)
    return {QStringLiteral("Menlo"), QStringLiteral("Monaco"), QStringLiteral("Courier New")};
#elif defined(Q_OS_WINDOWS)
    return {QStringLiteral("Cascadia Mono"), QStringLiteral("Consolas"), QStringLiteral("Courier New")};
#elif defined(Q_OS_OPENBSD) || defined(Q_OS_LINUX) || defined(Q_OS_UNIX)
    return {QStringLiteral("Noto Sans Mono"), QStringLiteral("DejaVu Sans Mono"), QStringLiteral("Liberation Mono"), QStringLiteral("Courier New")};
#else
    return {QStringLiteral("Monaco"), QStringLiteral("Courier New")};
#endif
}

QStringList withSystemFallback(QStringList families, QFontDatabase::SystemFont systemFont)
{
    appendDistinct(families, QFontDatabase::systemFont(systemFont).family());
    return families;
}

LoadResult loadFont(const char *label, std::initializer_list<const char *> candidates)
{
    QString path;
    for (const char *candidate : candidates) {
        const QString candidatePath = QString::fromLatin1(candidate);
        if (QFile::exists(candidatePath)) {
            path = candidatePath;
            break;
        }
    }
    if (path.isEmpty()) {
        qWarning() << "Embedded font resource is unavailable:" << label;
        return {};
    }

    const int id = QFontDatabase::addApplicationFont(path);
    if (id < 0) {
        qWarning() << "Embedded font could not be registered:" << path;
        return {};
    }

    const QStringList families = QFontDatabase::applicationFontFamilies(id);
    if (families.isEmpty() || families.constFirst().isEmpty()) {
        QFontDatabase::removeApplicationFont(id);
        qWarning() << "Embedded font has no usable family:" << path;
        return {};
    }
    return {true, families.constFirst()};
}

void installSubstitutions(const QString &requested, const QString &embedded, QStringList fallbacks)
{
    QStringList requestedFallbacks;
    if (!embedded.isEmpty() && embedded.compare(requested, Qt::CaseInsensitive) != 0)
        appendDistinct(requestedFallbacks, embedded);
    for (const QString &fallback : std::as_const(fallbacks))
        appendDistinct(requestedFallbacks, fallback);
    if (!requestedFallbacks.isEmpty())
        QFont::insertSubstitutions(requested, requestedFallbacks);

    if (!embedded.isEmpty() && embedded.compare(requested, Qt::CaseInsensitive) != 0) {
        QStringList embeddedFallbacks;
        for (const QString &fallback : std::as_const(fallbacks)) {
            if (fallback.compare(requested, Qt::CaseInsensitive) != 0
                && fallback.compare(embedded, Qt::CaseInsensitive) != 0)
                appendDistinct(embeddedFallbacks, fallback);
        }
        if (!embeddedFallbacks.isEmpty())
            QFont::insertSubstitutions(embedded, embeddedFallbacks);
    }
}

QString resolvedFamily(const QString &requested, const QString &embedded, const QStringList &fallbacks)
{
    if (!embedded.isEmpty())
        return embedded;
    const QString resolved = QFontInfo(QFont(requested)).family();
    if (!resolved.isEmpty())
        return resolved;
    if (!fallbacks.isEmpty())
        return fallbacks.constFirst();
    return requested;
}

QFont makeFont(const QString &family, int pixelSize, QFont::Weight weight)
{
    QFont font(family);
    font.setPixelSize(qMax(1, pixelSize));
    font.setWeight(weight);
    return font;
}

}

bool FontRegistry::registerFonts()
{
    auto *application = qobject_cast<QGuiApplication *>(QCoreApplication::instance());
    if (!application || application->thread() != QThread::currentThread())
        return false;

    RegistryState &state = registryState();
    QMutexLocker locker(&state.mutex);
    if (state.attempted)
        return state.embedded;
    state.attempted = true;

    const LoadResult regular = loadFont("body regular", {
        ":/fonts/Body-Regular.woff2",
        ":/fonts/Roobert-Regular.woff2"
    });
    const LoadResult medium = loadFont("body medium", {
        ":/fonts/Body-Medium.woff2",
        ":/fonts/Roobert-Medium.woff2"
    });
    const LoadResult mono = loadFont("code", {
        ":/fonts/Code-Regular.woff2",
        ":/fonts/FiraCode-Regular.woff2"
    });

    const QString embeddedBody = !regular.family.isEmpty() ? regular.family : medium.family;
    const QStringList generalFallbacks = withSystemFallback(bodyFallbacks(), QFontDatabase::GeneralFont);
    const QStringList fixedFallbacks = withSystemFallback(monoFallbacks(), QFontDatabase::FixedFont);
    installSubstitutions(requestedBodyFamily(), embeddedBody, generalFallbacks);
    installSubstitutions(requestedMonoFamily(), mono.family, fixedFallbacks);
    installSubstitutions(legacyMonoFamily(), mono.family, fixedFallbacks);

    state.body = resolvedFamily(requestedBodyFamily(), embeddedBody, generalFallbacks);
    state.mono = resolvedFamily(requestedMonoFamily(), mono.family, fixedFallbacks);
    state.embedded = regular.loaded && medium.loaded && mono.loaded;
    const QFont applicationFont = makeFont(state.body, 14, QFont::Normal);
    const bool embedded = state.embedded;
    locker.unlock();

    QGuiApplication::setFont(applicationFont);
    return embedded;
}

bool FontRegistry::registered()
{
    RegistryState &state = registryState();
    QMutexLocker locker(&state.mutex);
    return state.attempted;
}

bool FontRegistry::embeddedFontsAvailable()
{
    RegistryState &state = registryState();
    QMutexLocker locker(&state.mutex);
    return state.attempted && state.embedded;
}

QString FontRegistry::bodyFamily()
{
    registerFonts();
    RegistryState &state = registryState();
    QMutexLocker locker(&state.mutex);
    return state.body;
}

QString FontRegistry::monoFamily()
{
    registerFonts();
    RegistryState &state = registryState();
    QMutexLocker locker(&state.mutex);
    return state.mono;
}

QFont FontRegistry::bodyFont(int pixelSize, QFont::Weight weight)
{
    return makeFont(bodyFamily(), pixelSize, weight);
}

QFont FontRegistry::monoFont(int pixelSize, QFont::Weight weight)
{
    return makeFont(monoFamily(), pixelSize, weight);
}
