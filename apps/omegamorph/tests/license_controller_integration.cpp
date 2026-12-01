#include "license_controller_integration.h"

#include "core/LicenseController.h"
#include "models/BillingModel.h"
#include "services/ApiClient.h"

#include <QtTest/QtTest>

#include <QClipboard>
#include <QGuiApplication>

namespace {
QVariantMap validLicense(const QString &key)
{
    return {
        {QStringLiteral("found"), true},
        {QStringLiteral("active"), true},
        {QStringLiteral("valid"), true},
        {QStringLiteral("expired"), false},
        {QStringLiteral("reason"), QString()},
        {QStringLiteral("plan"), QStringLiteral("pro")},
        {QStringLiteral("product"), QStringLiteral("secondary")},
        {QStringLiteral("activated_at"), QStringLiteral("2026-01-01T00:00:00Z")},
        {QStringLiteral("expires_at"), QStringLiteral("2027-12-31T00:00:00Z")},
        {QStringLiteral("key"), key}
    };
}

void finish(ApiClient *api, quint64 operationId, const ApiResult &result)
{
    api->deliverLicenseResult(operationId, result);
}
}

void LicenseControllerIntegrationTest::activation_and_secret_lifecycle()
{
    qRegisterMetaType<ApiResult>();
    ApiClient api;
    api.setDeviceId(QStringLiteral("device-1"));
    BillingModel billing(&api);
    LicenseController controller(&api, &billing);
    const QString key = QStringLiteral("AB-123456");
    QSignalSpy successSpy(&controller, &LicenseController::activationSucceeded);
    const quint64 id = controller.activate(key);
    QVERIFY(id > 0);
    QCOMPARE(controller.activate(key), id);
    ApiResult result;
    result.ok = true;
    result.operationId = id;
    result.data = validLicense(key);
    result.data.insert(QStringLiteral("credits"), QVariantMap{
        {QStringLiteral("total"), 10.0},
        {QStringLiteral("credit_balance"), 8.0},
        {QStringLiteral("bonus_balance"), 2.0}
    });
    finish(&api, id, result);
    QCOMPARE(successSpy.count(), 1);
    QVERIFY(controller.licenseValid());
    QVERIFY(controller.activationSecretAvailable());
    QVERIFY(controller.maskedSecret() != key);
    QCOMPARE(controller.totalCredits(), 10.0);
    QCOMPARE(controller.takeActivationSecret(), key);
    QVERIFY(controller.takeActivationSecret().isEmpty());
    QVERIFY(controller.revealConsumed());
    QVERIFY(!controller.activationSecretAvailable());

    const quint64 statusId = controller.statusOperation();
    QVERIFY(statusId > 0);
    ApiResult status;
    status.ok = true;
    status.operationId = statusId;
    status.data = validLicense(key);
    finish(&api, statusId, status);
    QVERIFY(controller.statusLoaded());
    QVERIFY(controller.licenseValid());

    // Regression: a status read that answers "not found" must not destroy an
    // activation plaintext the user has not copied yet. The service may
    // report "not found" while a freshly activated license is reconciled, and
    // the one-time secret can only be revealed once.
    const quint64 revealId = controller.activate(key);
    QVERIFY(revealId > 0);
    ApiResult reveal;
    reveal.ok = true;
    reveal.operationId = revealId;
    reveal.data = validLicense(key);
    finish(&api, revealId, reveal);
    QVERIFY(controller.activationSecretAvailable());
    const quint64 missingId = controller.statusOperation();
    QVERIFY(missingId > 0);
    ApiResult missing;
    missing.ok = true;
    missing.operationId = missingId;
    missing.data = {
        {QStringLiteral("found"), false},
        {QStringLiteral("valid"), false},
        {QStringLiteral("expired"), false}
    };
    finish(&api, missingId, missing);
    QVERIFY(!controller.licenseFound());
    QVERIFY(controller.activationSecretAvailable());
    QCOMPARE(controller.takeActivationSecret(), key);
    QVERIFY(!controller.activationSecretAvailable());
    api.cancelAll();
}

void LicenseControllerIntegrationTest::activation_secret_native_clipboard_lifecycle()
{
    qRegisterMetaType<ApiResult>();
    ApiClient api;
    api.setDeviceId(QStringLiteral("device-1"));
    BillingModel billing(&api);
    LicenseController controller(&api, &billing);
    const QString key = QStringLiteral("AB-123456");
    QClipboard *clipboard = QGuiApplication::clipboard();
    QVERIFY(clipboard != nullptr);
    clipboard->clear(QClipboard::Clipboard);

    const quint64 activationId = controller.activate(key);
    QVERIFY(activationId > 0);
    ApiResult activation;
    activation.ok = true;
    activation.operationId = activationId;
    activation.data = validLicense(key);
    finish(&api, activationId, activation);
    QVERIFY(controller.activationSecretAvailable());
    QVERIFY(controller.copyActivationSecretToClipboard());
    QCOMPARE(clipboard->text(QClipboard::Clipboard), key);
    QVERIFY(controller.revealConsumed());
    QVERIFY(!controller.activationSecretAvailable());
    QVERIFY(!controller.copyActivationSecretToClipboard());
    QCOMPARE(clipboard->text(QClipboard::Clipboard), key);

    const quint64 statusId = controller.statusOperation();
    QVERIFY(statusId > 0);
    ApiResult status;
    status.ok = true;
    status.operationId = statusId;
    status.data = validLicense(key);
    finish(&api, statusId, status);
    QVERIFY(!controller.activationSecretAvailable());
    QVERIFY(controller.takeActivationSecret().isEmpty());
    QCOMPARE(clipboard->text(QClipboard::Clipboard), key);

    const quint64 secondActivationId = controller.activate(key);
    QVERIFY(secondActivationId > 0);
    ApiResult secondActivation;
    secondActivation.ok = true;
    secondActivation.operationId = secondActivationId;
    secondActivation.data = validLicense(key);
    finish(&api, secondActivationId, secondActivation);
    QVERIFY(controller.activationSecretAvailable());
    controller.clearActivationSecret();
    QVERIFY(!controller.activationSecretAvailable());
    QVERIFY(controller.takeActivationSecret().isEmpty());
    QCOMPARE(clipboard->text(QClipboard::Clipboard), key);
    api.cancelAll();
}

void LicenseControllerIntegrationTest::status_expiry_and_device_mismatch()
{
    qRegisterMetaType<ApiResult>();
    ApiClient api;
    api.setDeviceId(QStringLiteral("device-1"));
    LicenseController controller(&api);
    const QString key = QStringLiteral("AB-123456");
    const quint64 mismatchId = controller.refreshStatus(key);
    ApiResult mismatch;
    mismatch.ok = true;
    mismatch.operationId = mismatchId;
    mismatch.data = validLicense(key);
    mismatch.data.insert(QStringLiteral("reason"), QStringLiteral("device_mismatch"));
    mismatch.data.insert(QStringLiteral("device_id"), QStringLiteral("other-device"));
    finish(&api, mismatchId, mismatch);
    QVERIFY(controller.licenseFound());
    QVERIFY(!controller.licenseValid());
    QCOMPARE(controller.license().value(QStringLiteral("reason")).toString(), QStringLiteral("device_mismatch"));

    controller.resetLicense();
    const quint64 expiredId = controller.refreshStatus(key);
    ApiResult expired;
    expired.ok = true;
    expired.operationId = expiredId;
    expired.data = validLicense(key);
    expired.data.insert(QStringLiteral("expired"), true);
    expired.data.insert(QStringLiteral("expires_at"), QStringLiteral("2020-01-01T00:00:00Z"));
    finish(&api, expiredId, expired);
    QVERIFY(!controller.licenseValid());
    QVERIFY(controller.license().value(QStringLiteral("expired")).toBool());

    // A lookup is a different service contract than a status read, so it
    // supersedes an in-flight status request instead of silently answering
    // the status question with the lookup operation id.
    const quint64 statusId = controller.refreshStatus(key);
    QVERIFY(statusId > 0);
    const quint64 lookupId = controller.lookup(key);
    QVERIFY(lookupId > 0);
    QVERIFY(lookupId != statusId);
    QCOMPARE(controller.statusOperation(), lookupId);

    // A lookup may answer with the license's canonical secret, which the
    // service recovers independently of the submitted lookup term. The
    // response is authoritative for the owner's license.
    ApiResult lookup;
    lookup.ok = true;
    lookup.operationId = lookupId;
    lookup.data = validLicense(QStringLiteral("ZZ-999999"));
    finish(&api, lookupId, lookup);
    QVERIFY(controller.statusError().isEmpty());
    QVERIFY(controller.statusLoaded());
    QVERIFY(controller.licenseFound());
    QVERIFY(controller.licenseValid());
    api.cancelAll();
}

void LicenseControllerIntegrationTest::malformed_and_failure_redaction()
{
    qRegisterMetaType<ApiResult>();
    ApiClient api;
    LicenseController controller(&api);
    const QString key = QStringLiteral("AB-123456");
    const quint64 malformedId = controller.refreshStatus(key);
    ApiResult malformed;
    malformed.ok = true;
    malformed.operationId = malformedId;
    finish(&api, malformedId, malformed);
    QVERIFY(!controller.statusError().isEmpty());
    QVERIFY(!controller.statusLoaded());

    const quint64 activationId = controller.activate(key);
    ApiResult invalid;
    invalid.ok = true;
    invalid.operationId = activationId;
    invalid.data = {{QStringLiteral("valid"), false}};
    finish(&api, activationId, invalid);
    QVERIFY(!controller.activationError().isEmpty());

    const quint64 failedId = controller.activate(key);
    ApiResult failed;
    failed.operationId = failedId;
    failed.code = QStringLiteral("forbidden");
    failed.message = QStringLiteral("Failed AB-123456 and ab-123456");
    finish(&api, failedId, failed);
    QVERIFY(controller.activationError().contains(QStringLiteral("[protected key]")));
    QVERIFY(!controller.activationError().contains(key, Qt::CaseInsensitive));

    // Product identity: the service answers with the deployment's canonical
    // product id, which may be a renamed secondary slot. A secondary alias
    // must accept that canonical answer, an exact custom id must accept
    // itself, and an answer that fell back to the primary product is not a
    // license for this product slot.
    {
        ApiClient aliased;
        aliased.setDeviceId(QStringLiteral("device-1"));
        LicenseController aliasedController(&aliased);
        const quint64 aliasId = aliasedController.refreshStatus(QStringLiteral("AB-123456"));
        ApiResult aliasResult;
        aliasResult.ok = true;
        aliasResult.operationId = aliasId;
        aliasResult.data = validLicense(QStringLiteral("AB-123456"));
        aliasResult.data.insert(QStringLiteral("product"), QStringLiteral("acme-secondary"));
        finish(&aliased, aliasId, aliasResult);
        QVERIFY(aliasedController.statusError().isEmpty());
        QVERIFY(aliasedController.statusLoaded());
        QVERIFY(aliasedController.licenseValid());
        QCOMPARE(aliasedController.license().value(QStringLiteral("product")).toString(),
                 QStringLiteral("acme-secondary"));
        aliased.cancelAll();
    }
    {
        ApiClient custom;
        custom.setDeviceId(QStringLiteral("device-1"));
        QVERIFY(custom.setProductId(QStringLiteral("acme-secondary")));
        LicenseController customController(&custom);
        const quint64 customId = customController.refreshStatus(QStringLiteral("AB-123456"));
        ApiResult customResult;
        customResult.ok = true;
        customResult.operationId = customId;
        customResult.data = validLicense(QStringLiteral("AB-123456"));
        customResult.data.insert(QStringLiteral("product"), QStringLiteral("acme-secondary"));
        finish(&custom, customId, customResult);
        QVERIFY(customController.statusError().isEmpty());
        QVERIFY(customController.statusLoaded());
        QVERIFY(customController.licenseValid());
        custom.cancelAll();
    }
    {
        ApiClient aliased;
        aliased.setDeviceId(QStringLiteral("device-1"));
        LicenseController aliasedController(&aliased);
        const quint64 primaryId = aliasedController.refreshStatus(QStringLiteral("AB-123456"));
        ApiResult primaryResult;
        primaryResult.ok = true;
        primaryResult.operationId = primaryId;
        primaryResult.data = validLicense(QStringLiteral("AB-123456"));
        primaryResult.data.insert(QStringLiteral("product"), QStringLiteral("livemorph"));
        finish(&aliased, primaryId, primaryResult);
        QVERIFY(!aliasedController.statusError().isEmpty());
        QVERIFY(!aliasedController.statusLoaded());
        QVERIFY(!aliasedController.licenseValid());
        aliased.cancelAll();
    }

    // The QML boundary of a license result carries no key material, not even
    // when the service nests it inside another object.
    ApiResult boundary;
    boundary.operation = QStringLiteral("keys.status");
    boundary.path = QStringLiteral("/api/v1/keys/status");
    boundary.data = QVariantMap{
        {QStringLiteral("found"), true},
        {QStringLiteral("access_key"), key},
        {QStringLiteral("license"), QVariantMap{
            {QStringLiteral("key"), key},
            {QStringLiteral("plan"), QStringLiteral("pro")}}}
    };
    const QVariantMap safe = boundary.qmlData();
    QVERIFY(!safe.contains(QStringLiteral("access_key")));
    const QVariantMap nested = safe.value(QStringLiteral("license")).toMap();
    QVERIFY(!nested.contains(QStringLiteral("key")));
    QCOMPARE(nested.value(QStringLiteral("plan")).toString(), QStringLiteral("pro"));
    api.cancelAll();
}

void LicenseControllerIntegrationTest::stale_results_and_shutdown()
{
    qRegisterMetaType<ApiResult>();
    ApiClient api;
    LicenseController controller(&api);
    const quint64 id = controller.refreshStatus(QStringLiteral("AB-123456"));
    ApiResult stale;
    stale.operationId = id;
    stale.stale = true;
    finish(&api, id, stale);
    QCOMPARE(controller.statusOperation(), 0);
    QVERIFY(!controller.statusError().isEmpty());
    controller.shutdown();
    controller.shutdown();
    QCOMPARE(controller.statusOperation(), 0);
    QCOMPARE(controller.activationOperation(), 0);
    QVERIFY(controller.takeActivationSecret().isEmpty());

    // After a shutdown the caller is told the service is gone; an empty key
    // must not be reported as a key-format problem for a request that was
    // never sent.
    QCOMPARE(controller.activate(QString()), quint64(0));
    QVERIFY(controller.activationError().contains(QStringLiteral("not connected")));
    QVERIFY(!controller.activationError().contains(QStringLiteral("Enter a product license key")));
    QCOMPARE(controller.refreshStatus(), quint64(0));
    QVERIFY(controller.statusError().contains(QStringLiteral("not connected")));
    api.cancelAll();
}

QTEST_MAIN(LicenseControllerIntegrationTest)
#include "license_controller_integration.moc"
