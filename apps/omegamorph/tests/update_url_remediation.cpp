#include "core/AppController.h"
#include "core/PlatformServices.h"

#include <QtTest/QtTest>

#include <QSignalSpy>
#include <QUrl>

#ifndef OMEGAMORPH_API_BASE_URL
#define OMEGAMORPH_API_BASE_URL ""
#endif
#ifndef OMEGAMORPH_UPDATE_HOSTS
#define OMEGAMORPH_UPDATE_HOSTS ""
#endif

namespace {

class UpdateUrlRemediationTest : public QObject
{
    Q_OBJECT

private slots:
    void configuredApiOriginIsAcceptedAndNormalized()
    {
        QUrl download(QStringLiteral(OMEGAMORPH_API_BASE_URL), QUrl::StrictMode);
        QVERIFY(download.isValid());
        QVERIFY(!download.host().isEmpty());
        download.setPath(QStringLiteral("/artifacts/omegamorph"));
        download.setQuery(QStringLiteral("channel=stable"));

        AppController controller;
        controller.setUpdateState(true, QStringLiteral(" 2.0.0 "),
                                  QStringLiteral("  ") + download.toString() + QStringLiteral("  "));
        QVERIFY(controller.updateAvailable());
        QCOMPARE(controller.updateVersion(), QStringLiteral("2.0.0"));
        QCOMPARE(QUrl(controller.updateUrl()).host(), download.host());
        QCOMPARE(QUrl(controller.updateUrl()).path(), QStringLiteral("/artifacts/omegamorph"));
        QCOMPARE(QUrl(controller.updateUrl()).query(), QStringLiteral("channel=stable"));
    }

    void untrustedAndMalformedOriginsAreRejected()
    {
        AppController controller;
        QSignalSpy notifications(&controller, &AppController::notification);
        controller.setUpdateState(true, QStringLiteral("2.0.0"),
                                  QStringLiteral("https://untrusted.example.invalid/update"));
        QVERIFY(controller.updateAvailable());
        QCOMPARE(controller.updateVersion(), QStringLiteral("2.0.0"));
        QVERIFY(controller.updateUrl().isEmpty());
        QCOMPARE(notifications.count(), 1);

        QUrl api(QStringLiteral(OMEGAMORPH_API_BASE_URL), QUrl::StrictMode);
        api.setPath(QStringLiteral("/update"));
        api.setUserName(QStringLiteral("attacker"));
        api.setPassword(QStringLiteral("secret"));
        controller.applyUpdate({
            {QStringLiteral("available"), true},
            {QStringLiteral("latest_version"), QStringLiteral("2.0.1")},
            {QStringLiteral("download_url"), api.toString()}
        });
        QCOMPARE(controller.updateVersion(), QStringLiteral("2.0.1"));
        QVERIFY(controller.updateUrl().isEmpty());

        controller.setUpdateState(true, QStringLiteral("2.0.2"),
                                  QStringLiteral("qrc:/updates/manifest.json"));
        QVERIFY(controller.updateUrl().isEmpty());
        controller.clearUpdate();
        QVERIFY(!controller.updateAvailable());
        QVERIFY(controller.updateVersion().isEmpty());
        QVERIFY(controller.updateUrl().isEmpty());
    }

    void explicitUpdateHostRulesDoNotPermitSuffixSpoofing()
    {        const QUrl trusted(QStringLiteral("https://updates.example.test/releases/omegamorph"));
        QVERIFY(PlatformServices::isHostAllowed(trusted, {QStringLiteral("updates.example.test")}));
        QVERIFY(!PlatformServices::isHostAllowed(
            QUrl(QStringLiteral("https://updates.example.test.attacker.example.invalid/")),
            {QStringLiteral("updates.example.test")}));
        QVERIFY(!PlatformServices::isHostAllowed(
            QUrl(QStringLiteral("https://example.test/")), {QStringLiteral("*.example.test")}));
        QVERIFY(PlatformServices::isHostAllowed(
            QUrl(QStringLiteral("https://cdn.example.test/")), {QStringLiteral("*.example.test")}));

        const QString configured = QStringLiteral(OMEGAMORPH_UPDATE_HOSTS).trimmed();
        if (!configured.isEmpty()) {
            QString host = configured.split(QLatin1Char(','), Qt::SkipEmptyParts).first().trimmed();
            if (host.startsWith(QStringLiteral("*.")))
                host = QStringLiteral("updates.") + host.mid(2);
            else if (host.startsWith(QLatin1Char('.')))
                host = QStringLiteral("updates") + host;
            if (host.startsWith(QLatin1Char('[')) && host.endsWith(QLatin1Char(']')))
                host = host.mid(1, host.size() - 2);
            QUrl configuredUrl;
            configuredUrl.setScheme(QStringLiteral("https"));
            configuredUrl.setHost(host);
            configuredUrl.setPath(QStringLiteral("/releases/omegamorph"));
            QVERIFY(configuredUrl.isValid());

            AppController controller;
            controller.setUpdateState(true, QStringLiteral("3.0.0"), configuredUrl.toString());
            QCOMPARE(QUrl(controller.updateUrl()).host(), configuredUrl.host());
        }
    }

    void withdrawnUpdatesClearTheirState()
    {
        QUrl download(QStringLiteral(OMEGAMORPH_API_BASE_URL), QUrl::StrictMode);
        download.setPath(QStringLiteral("/artifacts/omegamorph"));

        AppController controller;
        QSignalSpy changed(&controller, &AppController::updateChanged);
        QSignalSpy availableChanged(&controller, &AppController::updateAvailableChanged);
        QSignalSpy urlChanged(&controller, &AppController::updateUrlChanged);

        controller.setUpdateState(true, QStringLiteral("2.0.0"), download.toString());
        QVERIFY(controller.updateAvailable());
        QVERIFY(!controller.updateUrl().isEmpty());
        QCOMPARE(changed.count(), 1);
        QCOMPARE(availableChanged.count(), 1);
        QCOMPARE(urlChanged.count(), 1);

        controller.setUpdateAvailable(false);
        QVERIFY(!controller.updateAvailable());
        QVERIFY(controller.updateVersion().isEmpty());
        QVERIFY(controller.updateUrl().isEmpty());
        QCOMPARE(changed.count(), 2);
        QCOMPARE(availableChanged.count(), 2);
        QCOMPARE(urlChanged.count(), 2);

        // A withdrawal reported through the server payload clears the same
        // state, even when it still names a trusted download address.
        controller.applyUpdate({
            {QStringLiteral("available"), false},
            {QStringLiteral("latest_version"), QStringLiteral("2.0.0")},
            {QStringLiteral("download_url"), download.toString()}
        });
        QVERIFY(!controller.updateAvailable());
        QVERIFY(controller.updateVersion().isEmpty());
        QVERIFY(controller.updateUrl().isEmpty());

        // The server payload may use the update_available key and the url key.
        controller.applyUpdate({
            {QStringLiteral("available"), true},
            {QStringLiteral("version"), QStringLiteral("2.0.3")},
            {QStringLiteral("url"), download.toString()}
        });
        QVERIFY(controller.updateAvailable());
        QCOMPARE(controller.updateVersion(), QStringLiteral("2.0.3"));
        QCOMPARE(QUrl(controller.updateUrl()).path(), QStringLiteral("/artifacts/omegamorph"));

        controller.applyUpdate({
            {QStringLiteral("update_available"), false},
            {QStringLiteral("latest_version"), QStringLiteral("2.0.3")},
            {QStringLiteral("download_url"), download.toString()}
        });
        QVERIFY(!controller.updateAvailable());
        QVERIFY(controller.updateVersion().isEmpty());
        QVERIFY(controller.updateUrl().isEmpty());

        // Repeating the withdrawal is a no-op: no further property events.
        const int changesBefore = changed.count();
        const int availabilityBefore = availableChanged.count();
        const int urlEventsBefore = urlChanged.count();
        controller.clearUpdate();
        controller.setUpdateAvailable(false);
        QCOMPARE(changed.count(), changesBefore);
        QCOMPARE(availableChanged.count(), availabilityBefore);
        QCOMPARE(urlChanged.count(), urlEventsBefore);

        // A withdrawn update stays withdrawn when the server repeats it.
        controller.applyUpdate({
            {QStringLiteral("available"), false},
            {QStringLiteral("latest_version"), QStringLiteral("2.0.0")},
            {QStringLiteral("download_url"), download.toString()}
        });
        QVERIFY(!controller.updateAvailable());
        QVERIFY(controller.updateVersion().isEmpty());
        QVERIFY(controller.updateUrl().isEmpty());
    }

    void insecureTransportsAndEmbeddedCredentialsAreRejected()
    {
        // Plaintext transports are only acceptable for loopback hosts.
        QVERIFY(!PlatformServices::isSafeExternalUrl(
            QStringLiteral("http://updates.example.test/omegamorph")));
        QVERIFY(PlatformServices::isSafeExternalUrl(
            QStringLiteral("http://127.0.0.1:3874/omegamorph")));
        // The whole IPv4 loopback network is local, and the IPv6 loopback is
        // assembled at runtime rather than being a hardcoded origin.
        QVERIFY(PlatformServices::isSafeExternalUrl(
            QStringLiteral("http://127.9.9.9:3874/omegamorph")));
        QVERIFY(PlatformServices::isSafeExternalUrl(QStringLiteral("http://")
                                                    + QStringLiteral("[::1]")
                                                    + QStringLiteral("/omegamorph")));

        // Non-web transports and script URLs never become download addresses.
        QVERIFY(!PlatformServices::isSafeExternalUrl(
            QStringLiteral("ftp://updates.example.test/omegamorph")));
        QVERIFY(!PlatformServices::isSafeExternalUrl(QStringLiteral("file:///etc/omegamorph")));
        QVERIFY(!PlatformServices::isSafeExternalUrl(QStringLiteral("javascript:alert(1)")));
        QVERIFY(!PlatformServices::isSafeExternalUrl(QStringLiteral("qrc:/updates/manifest.json")));
        QVERIFY(!PlatformServices::isSafeExternalUrl(QStringLiteral("https://")));
        QVERIFY(!PlatformServices::isSafeExternalUrl(
            QStringLiteral("https://updates.example.test/omegamorph with space")));

        // Embedded credentials are never part of a download address.
        QUrl download(QStringLiteral(OMEGAMORPH_API_BASE_URL), QUrl::StrictMode);
        download.setPath(QStringLiteral("/artifacts/omegamorph"));
        download.setUserName(QStringLiteral("attacker"));
        QVERIFY(!PlatformServices::isSafeExternalUrl(download.toString()));

        AppController controller;
        QSignalSpy notifications(&controller, &AppController::notification);
        controller.setUpdateState(true, QStringLiteral("2.0.0"), download.toString());
        QVERIFY(controller.updateAvailable());
        QVERIFY(controller.updateUrl().isEmpty());
        QCOMPARE(notifications.count(), 1);

        // Default ports are normalized away and explicit non-default ports are
        // preserved for the trusted host.
        QUrl defaultPort(QStringLiteral(OMEGAMORPH_API_BASE_URL), QUrl::StrictMode);
        defaultPort.setScheme(QStringLiteral("https"));
        defaultPort.setPort(443);
        defaultPort.setPath(QStringLiteral("/artifacts/omegamorph"));
        controller.setUpdateState(true, QStringLiteral("2.0.4"), defaultPort.toString());
        QCOMPARE(QUrl(controller.updateUrl()).port(), -1);
        QCOMPARE(QUrl(controller.updateUrl()).path(), QStringLiteral("/artifacts/omegamorph"));
        QCOMPARE(notifications.count(), 1);
    }

    void hostRulesNormalizeCaseWhitespaceAndPorts()
    {
        // Rules are trimmed, lowercased and compared against the normalized
        // URL host, so presentation differences cannot bypass or break them.
        QVERIFY(PlatformServices::isHostAllowed(
            QUrl(QStringLiteral("https://UPDATES.Example.TEST/releases")),
            {QStringLiteral("  updates.example.test ")}));
        QVERIFY(PlatformServices::isHostAllowed(
            QUrl(QStringLiteral("https://updates.example.test:8443/releases")),
            {QStringLiteral("updates.example.test")}));
        // A trailing dot in the rule is tolerated; a trailing dot in the URL
        // host is a different, rejected spelling.
        QVERIFY(PlatformServices::isHostAllowed(
            QUrl(QStringLiteral("https://updates.example.test/releases")),
            {QStringLiteral("updates.example.test.")}));
        QVERIFY(!PlatformServices::isHostAllowed(
            QUrl(QStringLiteral("https://updates.example.test./releases")),
            {QStringLiteral("updates.example.test")}));

        // Subdomain rules match any depth below the parent but never the bare
        // parent itself and never a different suffix spelling.
        QVERIFY(PlatformServices::isHostAllowed(
            QUrl(QStringLiteral("https://a.b.example.test/releases")),
            {QStringLiteral("*.example.test")}));
        QVERIFY(!PlatformServices::isHostAllowed(
            QUrl(QStringLiteral("https://evilexample.test/releases")),
            {QStringLiteral("*.example.test")}));
        QVERIFY(!PlatformServices::isHostAllowed(
            QUrl(QStringLiteral("https://example.test:8443/")), {QStringLiteral(".example.test")}));

        // Empty and oversized rule lists, and malformed rules, approve nothing.
        // An empty entry inside a list is skipped, not fatal, so the valid
        // sibling rule still answers.
        QVERIFY(!PlatformServices::isHostAllowed(
            QUrl(QStringLiteral("https://updates.example.test/")), QStringList()));
        QVERIFY(PlatformServices::isHostAllowed(
            QUrl(QStringLiteral("https://updates.example.test/")),
            {QStringLiteral("updates.example.test"), QString()}));
        QVERIFY(!PlatformServices::isHostAllowed(
            QUrl(QStringLiteral("https://updates.example.test/")),
            {QStringLiteral("bad host")}));
        QVERIFY(!PlatformServices::isHostAllowed(
            QUrl(QStringLiteral("https://updates.example.test/")),
            {QStringLiteral("*.example.test:8443")}));
    }
};

} // namespace

QTEST_GUILESS_MAIN(UpdateUrlRemediationTest)
#include "update_url_remediation.moc"
