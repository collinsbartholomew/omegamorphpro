#include "VirtualCameraHelper.h"
#include "StreamServer.h"

#include <QClipboard>
#include <QDesktopServices>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QGuiApplication>
#include <QProcess>
#include <QStandardPaths>
#include <QUrl>

#ifdef Q_OS_LINUX
#  include <fcntl.h>
#  include <unistd.h>
#  include <sys/ioctl.h>
#  include <linux/videodev2.h>
#  include <cstring>
#endif

namespace {
// Matches StreamServer's default m_port and Constants.defaultStreamPort —
// the port the MJPEG server prefers before any fallback bind.
constexpr int kDefaultStreamPort = 4789;
} // namespace

VirtualCameraHelper::VirtualCameraHelper(StreamServer *stream, QObject *parent)
    : QObject(parent)
    , m_stream(stream)
{
    detectObs();
}

void VirtualCameraHelper::setStatus(const QString &s)
{
    if (m_status == s)
        return;
    m_status = s;
    emit statusMessageChanged();
        emit obsBrowserSourceUrlChanged();
}

QString VirtualCameraHelper::obsBrowserSourceUrl() const
{
    if (!m_stream)
        return QStringLiteral("http://127.0.0.1:%1/stream").arg(kDefaultStreamPort);
    // While running this is the ACTUALLY BOUND port — StreamServer falls back
    // to preferred+1..+7 when the configured port is busy and urlDisplay()
    // reports serverPort(), so a fallback bind never shows a stale port here.
    const QString u = m_stream->urlDisplay();
    if (!u.isEmpty())
        return u;
    // Not running yet: preview the configured port (StreamServer.port keeps
    // the user's setting; it is never overwritten by the fallback bind).
    return QStringLiteral("http://127.0.0.1:%1/stream").arg(m_stream->port());
}

QStringList VirtualCameraHelper::setupSteps() const
{
    return {
        tr("1. Click “Start for OBS” in LiveMorph (starts the local MJPEG stream)."),
        tr("2. Open OBS Studio → Sources → + → Browser."),
        tr("3. Set URL to the LiveMorph stream address (copy button). Width/Height match your stage (e.g. 1280×720)."),
        tr("4. In OBS, click “Start Virtual Camera” (Controls dock)."),
        tr("5. In Zoom / Teams / Meet / Discord, choose the camera named “OBS Virtual Camera”."),
    };
}

QString VirtualCameraHelper::platformHint() const
{
#if defined(Q_OS_WIN)
    return tr("Windows: OBS 26+ includes Virtual Camera. Install OBS once, then use Browser Source + Start Virtual Camera.");
#elif defined(Q_OS_MACOS)
    return tr("macOS: OBS 26.1+ (30+ on macOS 13+). First time: start then stop Virtual Camera once so the system extension is ready.");
#elif defined(Q_OS_LINUX)
    return tr("Linux: OBS Virtual Camera uses v4l2loopback. Install v4l2loopback-dkms if OBS cannot start the virtual camera.");
#else
    return tr("Use OBS Studio’s built-in Virtual Camera with a Browser Source pointed at LiveMorph’s local stream.");
#endif
}

void VirtualCameraHelper::detectObs()
{
    m_obsInstalled = false;
    m_obsPath.clear();

    QStringList candidates;
#if defined(Q_OS_WIN)
    const QString pf = qEnvironmentVariable("ProgramFiles", QStringLiteral("C:/Program Files"));
    const QString pf86 = qEnvironmentVariable("ProgramFiles(x86)", QStringLiteral("C:/Program Files (x86)"));
    candidates << pf + QStringLiteral("/obs-studio/bin/64bit/obs64.exe")
               << pf86 + QStringLiteral("/obs-studio/bin/64bit/obs64.exe")
               << pf + QStringLiteral("/obs-studio/bin/32bit/obs32.exe");
#elif defined(Q_OS_MACOS)
    candidates << QStringLiteral("/Applications/OBS.app/Contents/MacOS/OBS")
               << QStringLiteral("/Applications/OBS.app");
#else
    candidates << QStringLiteral("/usr/bin/obs")
               << QStringLiteral("/usr/local/bin/obs")
               << QStringLiteral("/snap/bin/obs")
               << QStringLiteral("/var/lib/flatpak/exports/bin/com.obsproject.Studio");
    // PATH lookup is a LAST resort only — a user-writable dir earlier in PATH
    // would run an arbitrary binary. Fixed system locations are checked first,
    // and a PATH-resolved binary is only trusted when it lives OUTSIDE any
    // user-writable location (home dir, /tmp).
    const QString which = QStandardPaths::findExecutable(QStringLiteral("obs"));
    if (!which.isEmpty()) {
        const QString canonical = QFileInfo(which).canonicalFilePath();
        const QString home = QStandardPaths::writableLocation(QStandardPaths::HomeLocation);
        const bool inUserSpace = (!home.isEmpty() && canonical.startsWith(home + QLatin1Char('/')))
                                 || canonical.startsWith(QStringLiteral("/tmp/"));
        if (!inUserSpace)
            candidates.append(which); // append, never prepend
    }
#endif

    for (const QString &c : candidates) {
        if (QFileInfo::exists(c)) {
            m_obsInstalled = true;
            m_obsPath = c;
            break;
        }
    }
    emit obsInstalledChanged();
}

void VirtualCameraHelper::refreshObsDetection()
{
    detectObs();
    setStatus(m_obsInstalled
                  ? tr("OBS detected: %1").arg(m_obsPath)
                  : tr("OBS not found — install from https://obsproject.com"));
}

QStringList VirtualCameraHelper::detectLoopbackDevices() const
{
    QStringList out;
#ifdef Q_OS_LINUX
    QDir dev(QStringLiteral("/dev"));
    const auto entries = dev.entryList({QStringLiteral("video*")}, QDir::System);
    for (const QString &name : entries) {
        const QString path = QStringLiteral("/dev/") + name;
        const int fd = ::open(path.toUtf8().constData(), O_RDWR | O_NONBLOCK);
        if (fd < 0)
            continue;
        struct v4l2_capability cap {};
        if (ioctl(fd, VIDIOC_QUERYCAP, &cap) == 0) {
            const QString card = QString::fromUtf8(reinterpret_cast<const char *>(cap.card));
            const bool loop = card.contains(QStringLiteral("loopback"), Qt::CaseInsensitive)
                              || card.contains(QStringLiteral("OBS"), Qt::CaseInsensitive)
                              || (cap.capabilities & V4L2_CAP_VIDEO_OUTPUT);
            if (loop)
                out << path + QStringLiteral(" (") + card + QLatin1Char(')');
        }
        ::close(fd);
    }
#endif
    return out;
}

void VirtualCameraHelper::startForObs()
{
    if (!m_stream) {
        setStatus(tr("Stream server unavailable"));
        return;
    }

    // Always start MJPEG — this is the OBS Browser Source input
    if (!m_stream->running())
        m_stream->start();
    if (!m_stream->running()) {
        // start() tries the configured port plus up to 7 alternates before
        // giving up — say "near" so the message doesn't pin one wrong port.
        setStatus(tr("Could not start the local stream (ports around %1 are busy)")
                      .arg(m_stream->port()));
        return;
    }

    m_backend = QStringLiteral("obs-mjpeg");
    m_devicePath = obsBrowserSourceUrl();
    m_active = true;
    emit activeChanged();
    emit obsBrowserSourceUrlChanged();

    QString msg = tr("OBS feed live: %1 — add Browser Source in OBS, then Start Virtual Camera")
                      .arg(m_devicePath);
#ifdef Q_OS_LINUX
    // Frames go to the MJPEG stream only — there is no VIDIOC_QBUF path, so
    // never claim a loopback device as the output (OBS's own Virtual Camera
    // consumes the Browser Source). Detection stays informational, with an
    // explicit empty state when no loopback device exists.
    const QStringList loops = detectLoopbackDevices();
    if (!loops.isEmpty())
        msg += QStringLiteral(" · ") + tr("v4l2 loopback detected: %1").arg(loops.first());
    else
        msg += QStringLiteral(" · ") + tr("no v4l2 loopback device detected — install v4l2loopback-dkms for the OBS virtual camera");
#endif
    if (!m_obsInstalled)
        msg += QStringLiteral(" · ") + tr("OBS not detected — install from obsproject.com");
    setStatus(msg);
}

void VirtualCameraHelper::start()
{
    startForObs();
}

void VirtualCameraHelper::stop()
{
    m_active = false;
    m_backend.clear();
    m_devicePath.clear();
    emit activeChanged();
    emit obsBrowserSourceUrlChanged();
    setStatus(tr("Virtual camera / OBS helper stopped (MJPEG may still be running)"));
}

void VirtualCameraHelper::pushFrame(const QImage &frame)
{
    // MJPEG path only: StreamServer is fed from the camera pipeline in
    // main.cpp. No v4l2loopback write path exists (would need VIDIOC_QBUF with
    // format negotiation), so this intentionally does nothing.
    Q_UNUSED(frame);
}

void VirtualCameraHelper::copyObsUrl()
{
    if (m_stream && m_stream->running()) {
        m_stream->copyStreamUrl();
        setStatus(tr("Copied for OBS Browser Source: %1").arg(obsBrowserSourceUrl()));
        emit urlCopied();
        return;
    }
    const QString u = obsBrowserSourceUrl();
    if (auto *clip = QGuiApplication::clipboard()) {
        clip->setText(u);
        setStatus(tr("Copied for OBS Browser Source: %1").arg(u));
        emit urlCopied();
    }
}

void VirtualCameraHelper::openObsDownloadPage()
{
    QDesktopServices::openUrl(QUrl(QStringLiteral("https://obsproject.com/download")));
}

void VirtualCameraHelper::tryLaunchObs()
{
    detectObs();
    if (!m_obsInstalled || m_obsPath.isEmpty()) {
        openObsDownloadPage();
        setStatus(tr("OBS not installed — opened download page"));
        return;
    }
#if defined(Q_OS_MACOS)
    if (m_obsPath.endsWith(QStringLiteral(".app"))) {
        QProcess::startDetached(QStringLiteral("open"), {m_obsPath});
    } else {
        QProcess::startDetached(m_obsPath, {});
    }
#else
    QProcess::startDetached(m_obsPath, {});
#endif
    setStatus(tr("Launching OBS… then add Browser Source → %1").arg(obsBrowserSourceUrl()));
}
