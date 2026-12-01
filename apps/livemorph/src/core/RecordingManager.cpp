#include <QDebug>
#include "RecordingManager.h"
#include "CameraManager.h"
#include "SessionManager.h"
#include "MorphRecorder.h"
#include <QFile>
#include "ConfigManager.h"
#include "../services/BackendClient.h"
#include <QStandardPaths>
#include <QDir>
#include <QFileInfo>
#include <QDateTime>
#include <QDesktopServices>
#include <QTimer>
#include <QVariantMap>
#include <QUrl>
#include <QSettings>
#include <QRegularExpression>

namespace {
// A server-pushed recordings directory is only accepted when it lives inside
// the user's own home (or a standard writable location) — an arbitrary
// absolute path must not redirect recordings into e.g. ~/.ssh or /etc.
bool isAcceptableOutputDir(const QString &path)
{
    if (path.isEmpty() || !QDir(path).isAbsolute())
        return false;
    const QString clean = QDir::cleanPath(path);
    // Resolve symlinks on the longest existing ancestor so a symlink inside
    // $HOME (e.g. ~/Videos -> /etc) cannot pass this lexical check.
    QString existing = clean;
    while (!existing.isEmpty() && !QFileInfo::exists(existing))
        existing = QFileInfo(existing).path();
    const QString canon = QFileInfo(existing).canonicalFilePath();
    const QString resolved = canon.isEmpty() ? clean : canon + clean.mid(existing.size());
    const QString home = QFileInfo(QDir::homePath()).canonicalFilePath();
    if (!home.isEmpty() && (resolved == home || resolved.startsWith(home + QLatin1Char('/')))) {
        // Containment is not just "under $HOME": reject dot-directories and
        // sensitive dirs (e.g. ~/.ssh, ~/.gnupg) so a server-pushed or
        // hand-edited path cannot redirect recordings into them.
        static const QStringList kSensitive = {
            QStringLiteral(".ssh"), QStringLiteral(".gnupg"), QStringLiteral(".config"),
            QStringLiteral(".gnome"), QStringLiteral(".local"), QStringLiteral(".cache"),
            QStringLiteral(".aws"), QStringLiteral(".azure"), QStringLiteral(".kube"),
        };
        const QString rel = resolved.mid(home.size() + 1);
        const QString first = rel.section(QLatin1Char('/'), 0, 0);
        if (!first.startsWith(QLatin1Char('.')) && !kSensitive.contains(first))
            return true;
        return false;
    }
    const QStringList stdDirs = {
        QStandardPaths::writableLocation(QStandardPaths::MoviesLocation),
        QStandardPaths::writableLocation(QStandardPaths::DocumentsLocation),
        QStandardPaths::writableLocation(QStandardPaths::DownloadLocation),
        QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation),
    };
    for (const QString &d : stdDirs) {
        if (d.isEmpty())
            continue;
        const QString cd = QFileInfo(d).canonicalFilePath();
        if (!cd.isEmpty() && (resolved == cd || resolved.startsWith(cd + QLatin1Char('/'))))
            return true;
    }
    return false;
}

QString availableRecordingPath(const QString &path)
{
    if (!QFileInfo::exists(path))
        return path;
    const QFileInfo info(path);
    const QString base = info.completeBaseName();
    const QString suffix = info.suffix();
    for (int index = 1; index < 10000; ++index) {
        const QString candidate = info.absolutePath() + QLatin1Char('/') + base + QLatin1Char('-')
                                  + QString::number(index)
                                  + (suffix.isEmpty() ? QString() : QLatin1Char('.') + suffix);
        if (!QFileInfo::exists(candidate))
            return candidate;
    }
    return {};
}
} // namespace

RecordingManager::RecordingManager(ConfigManager *config, BackendClient *backend,
                                   CameraManager *camera, SessionManager *session, QObject *parent)
    : QObject(parent), m_config(config), m_backend(backend), m_camera(camera), m_session(session)
{
    const QString movies = QStandardPaths::writableLocation(QStandardPaths::MoviesLocation);
    const QString home = QStandardPaths::writableLocation(QStandardPaths::HomeLocation);
    const QString documents = QStandardPaths::writableLocation(QStandardPaths::DocumentsLocation);
    const QString appData = QStandardPaths::writableLocation(QStandardPaths::AppLocalDataLocation);
    if (!movies.isEmpty())
        m_outputDir = movies + QStringLiteral("/LiveMorph");
    else if (!home.isEmpty())
        m_outputDir = home + QStringLiteral("/Videos/LiveMorph");
    else if (!documents.isEmpty())
        m_outputDir = documents + QStringLiteral("/LiveMorph");
    else if (!appData.isEmpty())
        m_outputDir = appData + QStringLiteral("/recordings");
    // Restore the persisted recordings folder across launches — but validate
    // it like a server-pushed dir: a hand-edited settings file must not be
    // able to redirect recordings outside the user's folders.
    {
        const QString saved = QSettings(QStringLiteral("LiveMorph"), QStringLiteral("LiveMorph"))
                                  .value(QStringLiteral("recording/outputDir")).toString();
        if (!saved.isEmpty() && isAcceptableOutputDir(saved))
            m_outputDir = saved;
        else if (!saved.isEmpty())
            qWarning() << "RecordingManager: rejected persisted output dir:" << saved;
    }
    if (!m_outputDir.isEmpty())
        QDir().mkpath(m_outputDir);

    // Morph output frames → MorphRecorder (MP4 via GStreamer). Electron parity:
    // recording captures the REMOTE morph stream, not the camera.
    if (m_session) {
        connect(m_session, &SessionManager::morphFrameReady, this, &RecordingManager::onMorphFrame);
    }

    // Camera-path recordings finalize asynchronously (QMediaRecorder::stop
    // returns before the muxer closes the file). Promote the ".part" temp
    // only once the recorder reports StoppedState; surface failures either
    // way so a dead encoder cannot tick a phantom "recording" forever.
    if (m_camera) {
        connect(m_camera, &CameraManager::localRecordingStopped,
                this, [this](const QString &) {
            if (m_cameraFinalizePending) {
                m_cameraFinalizePending = false;
                if (promoteTempFile())
                    emit recordingSaved(m_lastPath);
                else
                    emit recordingFailed(m_lastError.isEmpty()
                                             ? tr("Recording kept as .part — recover it from Settings")
                                             : m_lastError);
                listRecent();
                return;
            }
            // Recording ended without stopRecording() — camera unplugged or
            // stopped mid-record. Finalize the session here.
            if (m_recording && m_captureSource == CaptureSource::Camera) {
                if (m_tickTimer) m_tickTimer->stop();
                if (m_maxDurationTimer) m_maxDurationTimer->stop();
                m_recording = false;
                setTransitioning(false);
                m_lastPath = m_currentPath;
                m_currentPath.clear();
                emit isRecordingChanged();
                emit lastRecordingChanged();
                emit recordingStopped(m_lastPath);
                emit elapsedChanged();
                if (promoteTempFile())
                    emit recordingSaved(m_lastPath);
                else
                    emit recordingFailed(m_lastError.isEmpty()
                                             ? tr("Recording kept as .part — recover it from Settings")
                                             : m_lastError);
                if (m_backend && m_backend->reachable())
                    m_backend->stopRecording(QStringLiteral("camera_stopped"));
                listRecent();
            }
        });
        connect(m_camera, &CameraManager::localRecordingFailed,
                this, [this](const QString &msg) {
            if (m_cameraFinalizePending) {
                // Failed while finalizing a stop — clear the recording state so
                // the UI doesn't stay stuck "recording" forever.
                m_cameraFinalizePending = false;
                setError(msg);
                if (m_recording) {
                    m_recording = false;
                    if (m_tickTimer) m_tickTimer->stop();
                    if (m_maxDurationTimer) m_maxDurationTimer->stop();
                    emit isRecordingChanged();
                    emit elapsedChanged();
                }
                m_lastPath = m_currentPath;
                m_currentPath.clear();
                emit lastRecordingChanged();
                emit recordingStopped(m_lastPath);
                emit recordingFailed(msg);
                listRecent();
                return;
            }
            // Failed at start / mid-recording (device unplugged etc.).
            if (m_recording && m_captureSource == CaptureSource::Camera) {
                setError(tr("Camera recording failed: %1").arg(msg));
                stopRecording(QStringLiteral("camera_error"));
            }
        });
    }

    if (m_backend) {
        connect(m_backend, &BackendClient::recordingsDirectoryReceived, this, [this](const QString &path) {
            QString resolved = path;
            if (!path.isEmpty() && !QDir(path).isAbsolute()) {
                const QString movies = QStandardPaths::writableLocation(QStandardPaths::MoviesLocation);
                if (!movies.isEmpty())
                    resolved = QDir(movies).absoluteFilePath(path);
            }
            if (isAcceptableOutputDir(resolved))
                setOutputDirectory(resolved);
            else if (!path.isEmpty())
                qWarning() << "RecordingManager: rejected server-provided output dir:" << path;
        });
        connect(m_backend, &BackendClient::recordingStarted, this, [this](const QVariantMap &) {
            // backend ack
        });
        connect(m_backend, &BackendClient::recordingStopped, this, [this](const QVariantMap &r) {
            // Backend echo only — recordingSaved is emitted locally in
            // stopRecording() so the toast works offline and never doubles.
            const QString p = r.value(QStringLiteral("path")).toString();
            if (!p.isEmpty() && p != m_lastPath) {
                m_lastPath = p;
                emit lastRecordingChanged();
            }
        });
        connect(m_backend, &BackendClient::recordingFinalized, this, [this](const QVariantMap &r) {
            const QString p = r.value(QStringLiteral("path"), m_lastPath).toString();
            emit recordingFinalized(p);
            listRecent();
        });
        connect(m_backend, &BackendClient::requestFailed, this, [this](const QString &ep, const QString &err) {
            if (ep.contains(QLatin1String("recording"))) {
                setError(err);
                emit recordingFailed(err);
            }
        });
    }

    QTimer::singleShot(500, this, [this]() {
        if (m_backend) m_backend->getRecordingsDirectory();
        listRecent();
        scanOrphans();
    });
}

qint64 RecordingManager::elapsedMs() const
{
    return m_recording ? m_timer.elapsed() : 0;
}

void RecordingManager::setOutputDirectory(const QString &dir)
{
    if (dir.isEmpty()) return;
    // QML-reachable: apply the same containment as server/persisted dirs so a
    // caller cannot redirect recordings outside the user's folders.
    const QString clean = QDir::cleanPath(QFileInfo(dir).absoluteFilePath());
    if (!isAcceptableOutputDir(clean)) {
        qWarning() << "RecordingManager: rejected output dir:" << dir;
        return;
    }
    if (m_outputDir == clean) return;
    m_outputDir = clean;
    QDir().mkpath(m_outputDir);
    QSettings(QStringLiteral("LiveMorph"), QStringLiteral("LiveMorph"))
        .setValue(QStringLiteral("recording/outputDir"), m_outputDir);
    emit outputDirectoryChanged();
    scanOrphans();   // rescan against the new folder
    listRecent();
}

void RecordingManager::setError(const QString &e)
{
    if (m_lastError == e) return;
    m_lastError = e;
    emit lastErrorChanged();
}

void RecordingManager::clearError()
{
    setError({});
}

void RecordingManager::setTransitioning(bool v)
{
    if (m_transitioning == v)
        return;
    m_transitioning = v;
    emit transitioningChanged();
}

bool RecordingManager::startRecording(const QString &characterId)
{
    // RAII: transitioning must clear on EVERY exit path — early returns used
    // to leave the spinner stuck on forever.
    struct TransitionGuard {
        RecordingManager *self;
        ~TransitionGuard() { self->setTransitioning(false); }
    } guard{this};
    setTransitioning(true); // starting state until the pipeline confirms
    if (m_recording) return false;
    // Restart-during-finalize guard: a previous camera recording may still be
    // inside QMediaRecorder's async stop window. Allowing a new start now
    // cross-wires the late localRecordingStopped onto the NEW live .part
    // (renames it to the OLD recording's final name). Block until finalize
    // completes — the user can retry a moment later.
    if (m_cameraFinalizePending) {
        setError(tr("Previous recording is still finalizing — try again in a moment"));
        emit recordingFailed(m_lastError);
        return false;
    }
    clearError();
    if (m_outputDir.isEmpty() || !QDir().mkpath(m_outputDir)) {
        setError(tr("Recording folder is not writable"));
        emit recordingFailed(m_lastError);
        return false;
    }

    // Extension must match the container the encoder actually writes: the
    // morph pipeline picks x264→mp4 or vp8→webm; the camera path is always MP4
    // (QMediaRecorder MPEG4/H264), so never name a camera save with the
    // configured morph extension.
    const bool morphPath = m_session && m_session->isActive();
    QString ext = morphPath ? MorphRecorder::containerExtension()
                            : QStringLiteral("mp4");
    // Defense in depth: the extension lands in a file name — sanitize even
    // though ConfigManager::setRecordingExtension already validates.
    static const QRegularExpression extRe(QStringLiteral("^[A-Za-z0-9]{1,8}$"));
    if (!extRe.match(ext).hasMatch())
        ext = QStringLiteral("mp4");
    // Millisecond precision: a stop+start within the same second must not
    // silently overwrite the previous recording.
    const QString name = QStringLiteral("LiveMorph_%1.%2")
                             .arg(QDateTime::currentDateTime().toString(QStringLiteral("yyyyMMdd_HHmmsszzz")), ext);
    m_currentPath = m_outputDir + QLatin1Char('/') + name;
    m_captureSource = CaptureSource::None;

    // Morph output path (Electron parity): record the remote transformed stream.
    // If no session is live and no camera exists, refuse — recording with no
    // recorder "succeeds" a file that is never created (silent fake save).
    if (m_session && m_session->isActive()) {
        if (!m_morphRec) m_morphRec = new MorphRecorder();
        // fps from the session tier: standard=24, hd=30 (recordings play at
        // real speed instead of hardcoding 30 → slow-motion standard files).
        const int fps = m_session->hdActive() ? 30 : 24;
        // MorphRecorder owns its ".part" sibling internally and renames to
        // the final path on clean close — pass the FINAL path here.
        QString recErr;
        // Bitrate from the Quality setting (Electron: Standard ~20 MB/min
        // ≈ 2.7 Mbps, High ~30 MB/min ≈ 4 Mbps). Balanced is the Qt key
        // that maps to Electron's "Standard".
        const QString quality = m_config ? m_config->recordingQuality()
                                         : QStringLiteral("balanced");
        const int bitrateKbps = (quality == QLatin1String("high")) ? 4000 : 2700;
        if (!m_morphRec->open(m_currentPath, fps, bitrateKbps, &recErr)) {
            setError(tr("Recorder pipeline failed to start: %1").arg(recErr));
            delete m_morphRec;
            m_morphRec = nullptr;
            emit recordingFailed(m_lastError);
            return false;
        }
        m_captureSource = CaptureSource::Morph;
        m_tempPath.clear();
    } else if (m_camera) {
        // Camera path: RecordingManager owns the ".part" temp (QMediaRecorder
        // cannot rename on our behalf).
        m_tempPath = m_currentPath + QStringLiteral(".part");
        const QString path = m_camera->startLocalRecording(m_tempPath);
        if (path.isEmpty()) {
            setError(tr("Could not start local camera recording"));
            m_tempPath.clear();
            emit recordingFailed(m_lastError);
            return false;
        }
        m_captureSource = CaptureSource::Camera;
    } else {
        setError(tr("Nothing to record — start a morph session first"));
        emit recordingFailed(m_lastError);
        return false;
    }

    m_recording = true;
    setTransitioning(false);
    m_timer.start();
    emit isRecordingChanged();
    emit recordingStarted(m_currentPath);

    // Optional metadata notify only — backend must not be required to encode.
    if (m_backend && m_backend->reachable()) {
        QVariantMap payload{
            {QStringLiteral("output_dir"), m_outputDir},
            {QStringLiteral("extension"), ext},
            {QStringLiteral("character"), characterId},
            {QStringLiteral("path"), m_currentPath},
            {QStringLiteral("source"), m_morphRec ? QStringLiteral("morph_stream") : QStringLiteral("local_camera")},
        };
        m_backend->startRecording(payload);
    }

    if (!m_tickTimer) {
        m_tickTimer = new QTimer(this);
        connect(m_tickTimer, &QTimer::timeout, this, [this]() {
            if (m_recording)
                emit elapsedChanged();
        });
    }
    m_tickTimer->start(500); // UI elapsed only; 2 Hz is enough

    // Electron parity: 45-minute hard cap on recording duration
    if (!m_maxDurationTimer) {
        m_maxDurationTimer = new QTimer(this);
        m_maxDurationTimer->setSingleShot(true);
        connect(m_maxDurationTimer, &QTimer::timeout, this, [this]() {
            if (m_recording) {
                setError(tr("Recording stopped — 45 minute limit reached"));
                stopRecording(QStringLiteral("max_duration"));
            }
        });
    }
    m_maxDurationTimer->start(45 * 60 * 1000);
    return true;
}

void RecordingManager::onMorphFrame(const QImage &img)
{
    if (m_morphRec && m_recording)
        m_morphRec->appendFrame(img);
}

bool RecordingManager::stopCapture()
{
    bool drained = true;
    if (m_morphRec) {
        QString recErr;
        drained = m_morphRec->close(&recErr);
        if (!drained)
            setError(recErr);
        delete m_morphRec;
        m_morphRec = nullptr;
        // MorphRecorder renamed its ".part" → final path itself on clean drain.
    }
    if (m_camera && m_captureSource == CaptureSource::Camera) {
        // Async: QMediaRecorder::stop() returns before the file is closed.
        // Promotion is deferred to localRecordingStopped (or the 5s watchdog
        // in stopRecording) so the rename never races the muxer.
        m_camera->stopLocalRecording();
    }
    return drained;
}

// Rename the camera ".part" temp to its final name. Returns false when the
// rename fails — the ".part" stays behind for orphan recovery.
bool RecordingManager::promoteTempFile()
{
    if (m_tempPath.isEmpty())
        return m_lastPath.isEmpty() ? false : QFile::exists(m_lastPath);
    if (m_tempPath == m_lastPath)
        return true;
    const QString destination = availableRecordingPath(m_lastPath);
    if (!destination.isEmpty() && QFile::rename(m_tempPath, destination)) {
        m_lastPath = destination;
        m_tempPath.clear();
        return true;
    }
    setError(tr("Could not finalize recording — kept as .part for recovery"));
    return false;
}

void RecordingManager::stopRecording(const QString &reason)
{
    // RAII: never leave transitioning=true behind on an early return.
    struct TransitionGuard {
        RecordingManager *self;
        ~TransitionGuard() { self->setTransitioning(false); }
    } guard{this};
    setTransitioning(true); // stopping state until finalize completes
    if (!m_recording) return;
    if (m_tickTimer)
        m_tickTimer->stop();
    if (m_maxDurationTimer)
        m_maxDurationTimer->stop();
    // Arm the finalize flag BEFORE the async camera stop can call back in.
    if (m_captureSource == CaptureSource::Camera)
        m_cameraFinalizePending = true;
    const bool savedClean = stopCapture();
    m_recording = false;
    setTransitioning(false);
    m_lastPath = m_currentPath;
    m_currentPath.clear();
    emit isRecordingChanged();
    emit lastRecordingChanged();
    emit recordingStopped(m_lastPath);
    emit elapsedChanged();

    if (m_captureSource == CaptureSource::Camera) {
        // Wait for QMediaRecorder's StoppedState to promote + toast; a 5s
        // watchdog finalizes anyway if the state change never arrives.
        m_cameraFinalizePending = true;
        QTimer::singleShot(5000, this, [this]() {
            if (!m_cameraFinalizePending)
                return;
            m_cameraFinalizePending = false;
            if (promoteTempFile())
                emit recordingSaved(m_lastPath);
            else
                emit recordingFailed(m_lastError.isEmpty()
                                         ? tr("Recording kept as .part — recover it from Settings")
                                         : m_lastError);
            listRecent();
        });
    } else {
        // Local-first save confirmation — the file is already on disk (or kept
        // as .part for orphan recovery). Do not depend on the backend echo.
        if (savedClean)
            emit recordingSaved(m_lastPath);
        else
            emit recordingFailed(m_lastError.isEmpty()
                                    ? tr("Recording kept as .part — recover it from Settings")
                                    : m_lastError);
    }

    if (m_backend && m_backend->reachable())
        m_backend->stopRecording(reason);

    // Auto-finalize after stop
    QTimer::singleShot(300, this, &RecordingManager::finalizeRecording);
}

RecordingManager::~RecordingManager()
{
    // Owner-of-last-resort: a live GStreamer recording must not outlive us.
    if (m_morphRec) {
        m_morphRec->close(); // finalize + promote the .part file
        delete m_morphRec;
        m_morphRec = nullptr;
    }
    if (m_recording) {
        m_recording = false;
        setTransitioning(false);
        emit isRecordingChanged();
    }
}

void RecordingManager::finalizeRecording()
{
    if (m_backend && m_backend->reachable())
        m_backend->finalizeRecording();
    if (!m_lastPath.isEmpty()) {
        // NOTE: recordingStopped already emitted recordingSaved; do NOT emit
        // it again here — double toast on every stop (main.qml shows both).
        emit recordingFinalized(m_lastPath);
    }
    listRecent();
}

void RecordingManager::revealLastRecording()
{
    revealPath(m_lastPath);
}

void RecordingManager::revealPath(const QString &path)
{
    if (path.isEmpty()) return;
    QDesktopServices::openUrl(QUrl::fromLocalFile(QFileInfo(path).absolutePath()));
}

void RecordingManager::pickOutputDirectory(const QString &path)
{
    if (!path.isEmpty())
        setOutputDirectory(path);
}

void RecordingManager::pickOutputDirectoryFromUrl(const QString &url)
{
    const QUrl u(url);
    pickOutputDirectory(u.isLocalFile() ? u.toLocalFile() : url);
}

void RecordingManager::scanOrphans()
{
    m_orphans.clear();
    QDir dir(m_outputDir);
    // Generic ".part" glob: catches crashed morph recordings (<final>.part —
    // owned by MorphRecorder) AND legacy double-suffixed (<final>.part.part)
    // leftovers, regardless of the configured extension.
    const auto files = dir.entryInfoList({QStringLiteral("*.part"), QStringLiteral("*.tmp.mp4")},
                                          QDir::Files);
    for (const QFileInfo &fi : files) {
        const QString ap = fi.absoluteFilePath();
        if (ap == m_tempPath) continue;                              // live camera temp
        if (ap == m_currentPath + QStringLiteral(".part")) continue; // live morph temp
        m_orphans.append(QVariantMap{
            {QStringLiteral("path"), fi.absoluteFilePath()},
            {QStringLiteral("name"), fi.fileName()},
            {QStringLiteral("size"), fi.size()},
            {QStringLiteral("modified"), fi.lastModified().toString(Qt::ISODate)},
        });
    }
    emit orphanRecordingsChanged();
}

void RecordingManager::recoverOrphan(const QString &path)
{
    QFileInfo fi(path);
    if (!fi.exists()) return;
    // QML-supplied path: only allow operating inside the canonical output dir.
    const QString outCanon = QFileInfo(m_outputDir).canonicalFilePath();
    if (outCanon.isEmpty() || !QDir(outCanon).exists()) return;
    if (!fi.canonicalFilePath().startsWith(outCanon + QLatin1Char('/'))) {
        qWarning() << "recoverOrphan: refusing path outside output dir:" << path;
        return;
    }
    // Strip the full temp suffix chain: "x.mp4.part.part" → "x.mp4";
    // "x.webm.part" → "x.webm"; "x.tmp.mp4" → "x" (ext re-added below).
    QString base = fi.fileName();
    while (base.endsWith(QLatin1String(".part")))
        base.chop(QStringLiteral(".part").size());
    if (base.endsWith(QLatin1String(".tmp.mp4")))
        base.chop(QStringLiteral(".tmp.mp4").size());
    bool hasExt = false;
    const QStringList knownExts = { QStringLiteral(".mp4"), QStringLiteral(".webm"),
                                     QStringLiteral(".mov"), QStringLiteral(".mkv") };
    for (const QString &e : knownExts) {
        if (base.endsWith(e, Qt::CaseInsensitive)) { hasExt = true; break; }
    }
    if (!hasExt)
        base += QStringLiteral(".mp4");
    const QString dest = availableRecordingPath(m_outputDir + QLatin1Char('/') + base);
    if (dest.isEmpty() || !QFile::rename(path, dest))
        return;
    m_lastPath = dest;
    emit lastRecordingChanged();
    emit recordingSaved(dest);
    scanOrphans();
    listRecent();
}

void RecordingManager::dismissOrphan(const QString &path)
{
    // Same containment rule as recoverOrphan — QML-supplied path.
    const QString outCanon = QFileInfo(m_outputDir).canonicalFilePath();
    if (outCanon.isEmpty() || !QDir(outCanon).exists()) return;
    if (!QFileInfo(path).canonicalFilePath().startsWith(outCanon + QLatin1Char('/'))) {
        qWarning() << "dismissOrphan: refusing path outside output dir:" << path;
        return;
    }
    QFile::remove(path);
    scanOrphans();
}

void RecordingManager::listRecent()
{
    m_recent.clear();
    QDir dir(m_outputDir);
    const auto files = dir.entryInfoList({QStringLiteral("*.mp4"), QStringLiteral("*.webm"),
                                           QStringLiteral("*.mov"), QStringLiteral("*.mkv")},
                                          QDir::Files, QDir::Time);
    int n = 0;
    for (const QFileInfo &fi : files) {
        if (++n > 20) break;
        const qint64 sz = fi.size();
        const QString sizeText = sz >= 1048576 ? QString::number(sz / 1048576.0, 'f', 1) + QStringLiteral(" MB")
                              : sz >= 1024 ? QString::number(sz / 1024) + QStringLiteral(" KB")
                              : QString::number(sz) + QStringLiteral(" B");
        m_recent.append(QVariantMap{
            {QStringLiteral("path"), fi.absoluteFilePath()},
            {QStringLiteral("name"), fi.fileName()},
            {QStringLiteral("fileName"), fi.fileName()},
            {QStringLiteral("size"), sz},
            {QStringLiteral("sizeText"), sizeText},
            {QStringLiteral("modified"), fi.lastModified().toString(Qt::ISODate)},
            {QStringLiteral("dateText"), fi.lastModified().toString(QStringLiteral("MMM d, h:mm"))},
        });
    }
    emit recentRecordingsChanged();
}
