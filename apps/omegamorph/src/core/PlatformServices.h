#pragma once

#include <QMargins>
#include <QObject>
#include <QPointer>
#include <QSize>
#include <QString>
#include <QStringList>
#include <QUrl>
#include <QVariantMap>

class QGuiApplication;
class QScreen;
class QWindow;

class PlatformServices final : public QObject
{
    Q_OBJECT
    Q_DISABLE_COPY(PlatformServices)

    Q_PROPERTY(QString platform READ platform CONSTANT)
    Q_PROPERTY(bool desktop READ isDesktop CONSTANT)
    Q_PROPERTY(bool mobile READ isMobile CONSTANT)
    Q_PROPERTY(bool canRevealFiles READ canRevealFiles CONSTANT)
    Q_PROPERTY(QVariantMap capabilities READ capabilities CONSTANT)
    Q_PROPERTY(QVariantMap safeAreaInsets READ safeAreaInsets NOTIFY safeAreaInsetsChanged)
    Q_PROPERTY(QString lastError READ lastError NOTIFY lastErrorChanged)

public:
    explicit PlatformServices(QObject *parent = nullptr);
    ~PlatformServices() override;

    static QString platform();
    static bool isDesktop();
    static bool isMobile();
    static bool canRevealFiles();
    QVariantMap capabilities() const;
    // Deterministic capability profile for a given platform shape. The runtime
    // capabilities() uses the live platform; tests use this helper to prove
    // that mobile builds do not claim desktop-only capabilities.
    static QVariantMap capabilityProfile(bool desktop, bool mobile, bool systemBrowser,
                                         bool clipboard, bool revealFiles);
    QVariantMap safeAreaInsets() const;
    // Bind insets to the application content window. QWindow safe-area margins
    // include per-window display cutouts that QScreen work areas cannot describe.
    void setSafeAreaWindow(QWindow *window);
    static QVariantMap safeAreaInsetsForMargins(const QMargins &margins,
                                                const QSize &windowSize);
    Q_INVOKABLE bool hasCapability(const QString &name) const;
    Q_INVOKABLE QString capabilityUnavailableReason(const QString &name) const;

    static QUrl validatedExternalUrl(const QString &raw);
    static bool isSafeExternalUrl(const QString &raw);
    static bool isHostAllowed(const QUrl &url, const QStringList &allowedHosts);
    static QVariantMap parseDeepLink(const QString &raw);
    static QVariantMap parseDeepLink(const QString &raw, const QStringList &allowedSchemes);
    static QString paymentOrderIdFromDeepLink(const QString &raw);
    static QString paymentOrderIdFromDeepLink(const QString &raw, const QStringList &allowedSchemes);
    // The schemes this build answers to: the native application scheme plus
    // the configured product id the backend uses for its browser return links.
    static QStringList normalizedDeepLinkSchemes(const QStringList &schemes);
    // True for identifiers that can be used as a URI scheme.
    static bool isValidDeepLinkScheme(const QString &scheme);

    Q_INVOKABLE bool openExternal(const QString &url);
    Q_INVOKABLE bool openBrowser(const QString &url);
    Q_INVOKABLE bool openTrustedUrl(const QString &url, const QStringList &allowedHosts);
    Q_INVOKABLE bool handleDeepLink(const QString &url);
    // Thread-safe native adapter entry point. Delivery is queued through the
    // same QFileOpenEvent path used by Qt's Apple platform integration.
    static bool postNativeUrl(const QUrl &url);
    void setDeepLinkSchemes(const QStringList &schemes);
    bool setPaymentReturnScheme(const QString &scheme);
    QStringList deepLinkSchemes() const;
    Q_INVOKABLE bool copyText(const QString &text);
    Q_INVOKABLE bool copyToClipboard(const QString &text);
    Q_INVOKABLE bool clearClipboard();
    Q_INVOKABLE bool revealPath(const QString &path);
    Q_INVOKABLE bool reveal(const QString &path);

    QString lastError() const;

protected:
    bool eventFilter(QObject *watched, QEvent *event) override;

signals:
    // A validated payment return. The reference is the provider reference the
    // backend echoed into the return link; it is empty for the native form.
    void paymentReturnReceived(const QString &orderId, const QString &reference);
    void deepLinkRejected(const QString &reason);
    // A syntactically valid application link that is not a payment return. The
    // application owns route validation for these links.
    void deepLinkReceived(const QString &url);
    void operationFailed(const QString &operation, const QString &reason);
    void safeAreaInsetsChanged();
    void lastErrorChanged();

private slots:
    void handleNativeUrl(const QUrl &url);

private:
    bool fail(const QString &operation, const QString &reason);
    void clearError();
    bool revealNativeFile(const QString &path);
    bool openLocalDirectory(const QString &path);
    void setSafeAreaScreen(QScreen *screen);

    QPointer<QGuiApplication> m_application;
    QPointer<QWindow> m_safeAreaWindow;
    QPointer<QScreen> m_safeAreaScreen;
    QMetaObject::Connection m_safeAreaMarginsConnection;
    QMetaObject::Connection m_safeAreaWindowScreenConnection;
    QMetaObject::Connection m_safeAreaWindowWidthConnection;
    QMetaObject::Connection m_safeAreaWindowHeightConnection;
    QMetaObject::Connection m_safeAreaGeometryConnection;
    QMetaObject::Connection m_safeAreaAvailableGeometryConnection;
    QString m_lastError;
    QString m_paymentReturnScheme;
    QStringList m_deepLinkSchemes{QStringLiteral("omegamorph")};
    QStringList m_registeredUrlSchemes;
};
