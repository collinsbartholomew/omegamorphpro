#include "core/LicenseController.h"
#include "services/ApiClient.h"

#include <QtTest/QtTest>

#include <QMetaMethod>

namespace {

class LicenseSecretRemediationTest : public QObject
{
    Q_OBJECT

private slots:
    void activationPlaintextIsNotQmlInvokable()
    {
        QCOMPARE(LicenseController::staticMetaObject.indexOfMethod("takeActivationSecret()"), -1);
        LicenseController controller;
        QString plaintext;
        const bool invoked = QMetaObject::invokeMethod(
            &controller, "takeActivationSecret", Qt::DirectConnection,
            Q_RETURN_ARG(QString, plaintext));
        QVERIFY(!invoked);
        QVERIFY(plaintext.isEmpty());
        QVERIFY(!controller.activationSecretAvailable());
        QCOMPARE(controller.displayedSecret(), QStringLiteral("Protected · plaintext not returned"));
    }

    void rawActivationIsNotQmlInvokable()
    {
        QCOMPARE(ApiClient::staticMetaObject.indexOfMethod("activateLicenseKey(QString)"), -1);
        QCOMPARE(ApiClient::staticMetaObject.indexOfMethod("validateKey(QString)"), -1);
        QVERIFY(LicenseController::staticMetaObject.indexOfMethod(
                    "copyActivationSecretToClipboard()") >= 0);
    }

    void nestedSecretsNeverReachTheQmlBoundary()
    {
        qRegisterMetaType<ApiResult>();
        ApiClient api;
        api.setDeviceId(QStringLiteral("device-1"));
        LicenseController controller(&api);
        const QString key = QStringLiteral("AB-123456");
        const quint64 operation = controller.activate(key);
        QVERIFY(operation > 0);
        ApiResult result;
        result.ok = true;
        result.operationId = operation;
        result.operation = QStringLiteral("keys.validate");
        result.path = QStringLiteral("/api/v1/keys/validate");
        result.data = {
            {QStringLiteral("found"), true},
            {QStringLiteral("valid"), true},
            {QStringLiteral("active"), true},
            {QStringLiteral("expired"), false},
            {QStringLiteral("plan"), QStringLiteral("pro")},
            {QStringLiteral("product"), QStringLiteral("secondary")},
            {QStringLiteral("access_key"), key},
            {QStringLiteral("key"), key},
            {QStringLiteral("license"), QVariantMap{{QStringLiteral("key"), key}}}
        };
        api.deliverLicenseResult(operation, result);

        // The one-time plaintext stays native-only: every QML-visible value
        // carries a mask or a boolean, never the key itself.
        QVERIFY(controller.activationSecretAvailable());
        QVERIFY(!controller.maskedSecret().contains(key));
        QVERIFY(!controller.displayedSecret().contains(key));
        const QVariantMap license = controller.license();
        for (auto it = license.cbegin(); it != license.cend(); ++it)
            QVERIFY(!it.value().toString().contains(key));

        // The nested payload is filtered at the QML boundary as well.
        const QVariantMap safe = result.qmlData();
        QVERIFY(!safe.contains(QStringLiteral("access_key")));
        QVERIFY(!safe.contains(QStringLiteral("key")));
        QVERIFY(!safe.value(QStringLiteral("license")).toMap().contains(QStringLiteral("key")));
        api.cancelAll();
    }
};

} // namespace

QTEST_GUILESS_MAIN(LicenseSecretRemediationTest)
#include "license_secret_remediation.moc"
