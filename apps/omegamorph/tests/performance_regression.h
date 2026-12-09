#pragma once

#include <QByteArray>
#include <QFile>
#include <QString>
#include <QtGlobal>

// Linux exposes resident memory synchronously through procfs, which makes the
// memory gates independent of allocator statistics and external sampling tools.
// Other platforms retain the timing and correctness gates; an unavailable RSS
// reading is reported as such rather than guessed.
namespace PerformanceRegression {

inline qint64 processRssKiB(qint64 processId = 0)
{
#ifdef Q_OS_LINUX
    const QString path = processId > 0
        ? QStringLiteral("/proc/%1/status").arg(processId)
        : QStringLiteral("/proc/self/status");
    QFile status(path);
    if (!status.open(QIODevice::ReadOnly | QIODevice::Text))
        return -1;
    const QList<QByteArray> lines = status.readAll().split('\n');
    for (const QByteArray &line : lines) {
        if (!line.startsWith("VmRSS:"))
            continue;
        bool ok = false;
        const qint64 value = line.mid(6).trimmed().split(' ').value(0).toLongLong(&ok);
        return ok && value >= 0 ? value : -1;
    }
#else
    Q_UNUSED(processId)
#endif
    return -1;
}

inline qint64 rssGrowthKiB(qint64 before, qint64 after)
{
    return before < 0 || after < 0 ? -1 : (after > before ? after - before : 0);
}

inline constexpr qint64 sanitizerRssCeilingKiB(qint64 normal, qint64 instrumented)
{
#if defined(__SANITIZE_ADDRESS__) || defined(__SANITIZE_THREAD__)
    Q_UNUSED(normal)
    return instrumented;
#else
    Q_UNUSED(instrumented)
    return normal;
#endif
}

} // namespace PerformanceRegression
