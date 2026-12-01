#include "account_services_integration.h"

#include "core/AccountServices.h"

#include <QtTest/QtTest>

namespace {
void finish(ApiClient *api, quint64 operationId, const ApiResult &result)
{
    QMetaObject::invokeMethod(api, "requestFinished", Qt::DirectConnection,
                              Q_ARG(quint64, operationId), Q_ARG(ApiResult, result));
}
}

void AccountServicesIntegrationTest::support_validation_and_success()
{
    qRegisterMetaType<ApiResult>();
    ApiClient api;
    AccountServices services(&api);
    QCOMPARE(services.createSupportTicket(QStringLiteral(" "), QStringLiteral("message")), 0);
    QCOMPARE(services.lastErrorCode(), QStringLiteral("validation"));
    QVERIFY(!services.isBusy());

    // A service without an API client is not "busy": the two conditions are
    // reported with distinct codes so the caller can tell them apart.
    AccountServices detached(nullptr);
    QCOMPARE(detached.createSupportTicket(QStringLiteral("Subject"), QStringLiteral("Message")),
             quint64(0));
    QCOMPARE(detached.lastErrorCode(), QStringLiteral("not_connected"));
    QVERIFY(detached.lastError().contains(QStringLiteral("not connected")));

    QSignalSpy createdSpy(&services, &AccountServices::supportTicketCreated);
    const quint64 id = services.createSupportTicket(QStringLiteral("Subject"), QStringLiteral("Detailed message"));
    QVERIFY(id > 0);
    QVERIFY(services.isBusy());

    // Only one account operation may run at a time.
    QCOMPARE(services.refreshProfile(), quint64(0));
    QCOMPARE(services.lastErrorCode(), QStringLiteral("busy"));

    ApiResult result;
    result.ok = true;
    result.data = {{QStringLiteral("id"), QStringLiteral("ticket-1")}};
    finish(&api, id, result);
    QCOMPARE(createdSpy.count(), 1);
    QCOMPARE(services.lastTicket().value(QStringLiteral("id")).toString(), QStringLiteral("ticket-1"));
    QVERIFY(!services.isBusy());

    // A ticket response without a ticket identifier is not a usable ticket:
    // it is rejected instead of being reported as a created ticket.
    QSignalSpy failureSpy(&services, &AccountServices::supportTicketFailed);
    const quint64 invalidId = services.createSupportTicket(QStringLiteral("Subject"),
                                                           QStringLiteral("Detailed message"));
    QVERIFY(invalidId > 0);
    ApiResult invalid;
    invalid.ok = true;
    invalid.data = {{QStringLiteral("ok"), true}};
    finish(&api, invalidId, invalid);
    QCOMPARE(failureSpy.count(), 1);
    QCOMPARE(services.lastErrorCode(), QStringLiteral("invalid_response"));
    QVERIFY(services.lastTicket().isEmpty());
    QVERIFY(!services.isBusy());
    api.cancelAll();
}

void AccountServicesIntegrationTest::profile_export_and_delete()
{
    qRegisterMetaType<ApiResult>();
    ApiClient api;
    AccountServices services(&api);
    const quint64 profileId = services.refreshProfile();
    QVERIFY(profileId > 0);
    ApiResult profile;
    profile.ok = true;
    profile.data = {{QStringLiteral("email"), QStringLiteral("user@example.com")}};
    finish(&api, profileId, profile);
    QCOMPARE(services.profile().value(QStringLiteral("email")).toString(), QStringLiteral("user@example.com"));

    // An empty profile payload is an invalid response; the last good profile
    // is kept instead of being replaced with nothing.
    const quint64 emptyProfileId = services.refreshProfile();
    QVERIFY(emptyProfileId > 0);
    ApiResult emptyProfile;
    emptyProfile.ok = true;
    finish(&api, emptyProfileId, emptyProfile);
    QCOMPARE(services.lastErrorCode(), QStringLiteral("invalid_response"));
    QCOMPARE(services.profile().value(QStringLiteral("email")).toString(),
             QStringLiteral("user@example.com"));
    QVERIFY(!services.isBusy());

    QSignalSpy exportSpy(&services, &AccountServices::exportCompleted);
    const quint64 exportId = services.exportAccount();
    QVERIFY(exportId > 0);
    ApiResult exported;
    exported.ok = true;
    exported.data = {{QStringLiteral("content"), QStringLiteral("{\"user\":true}")}};
    finish(&api, exportId, exported);
    QCOMPARE(exportSpy.count(), 1);
    QVERIFY(services.exportReady());
    QVERIFY(!services.exportContent().isEmpty());

    const quint64 deleteId = services.deleteAccount();
    QVERIFY(deleteId > 0);
    ApiResult deleted;
    deleted.ok = true;
    finish(&api, deleteId, deleted);
    QVERIFY(services.accountDeleted());
    QVERIFY(!services.isBusy());
    services.reset();
    QVERIFY(!services.accountDeleted());
    QVERIFY(!services.exportReady());
    QVERIFY(services.lastTicket().isEmpty());
    QCOMPARE(services.profile().value(QStringLiteral("email")).toString(),
             QStringLiteral("user@example.com"));

    // A cancelled request is not an operation failure: the operation ends
    // quietly and no failure signal is raised for it.
    QSignalSpy cancelFailureSpy(&services, &AccountServices::supportTicketFailed);
    const quint64 cancelledId = services.createSupportTicket(QStringLiteral("Subject"),
                                                             QStringLiteral("Detailed message"));
    QVERIFY(cancelledId > 0);
    services.cancelCurrent();
    QVERIFY(!services.isBusy());
    QCOMPARE(cancelFailureSpy.count(), 0);
    QCOMPARE(services.lastErrorCode(), QStringLiteral("cancelled"));
    QVERIFY(services.lastError().isEmpty());

    // A reset abandons the running request without reporting a failure.
    QSignalSpy resetFailureSpy(&services, &AccountServices::supportTicketFailed);
    const quint64 resetId = services.createSupportTicket(QStringLiteral("Subject"),
                                                         QStringLiteral("Detailed message"));
    QVERIFY(resetId > 0);
    services.reset();
    QVERIFY(!services.isBusy());
    QCOMPARE(resetFailureSpy.count(), 0);
    QVERIFY(services.lastError().isEmpty());
    QVERIFY(services.lastErrorCode().isEmpty());
    api.cancelAll();
}

void AccountServicesIntegrationTest::failures_and_stale_results()
{
    qRegisterMetaType<ApiResult>();
    ApiClient api;
    AccountServices services(&api);
    QSignalSpy failureSpy(&services, &AccountServices::supportTicketFailed);
    const quint64 id = services.createSupportTicket(QStringLiteral("Subject"), QStringLiteral("Message"));
    QVERIFY(id > 0);
    ApiResult failure;
    failure.code = QStringLiteral("forbidden");
    failure.message = QStringLiteral("Not allowed");
    finish(&api, id, failure);
    QCOMPARE(failureSpy.count(), 1);
    QCOMPARE(services.lastErrorCode(), QStringLiteral("forbidden"));
    QVERIFY(!services.isBusy());

    // A rate-limited answer reports when the caller may retry.
    const quint64 limitedId = services.createSupportTicket(QStringLiteral("Subject"),
                                                           QStringLiteral("Message"));
    QVERIFY(limitedId > 0);
    ApiResult limited;
    limited.code = QStringLiteral("rate_limited");
    limited.message = QStringLiteral("Too many attempts");
    limited.retryAfterSeconds = 30;
    finish(&api, limitedId, limited);
    QCOMPARE(services.lastErrorCode(), QStringLiteral("rate_limited"));
    QVERIFY(services.lastError().contains(QStringLiteral("30")));

    const quint64 staleId = services.createSupportTicket(QStringLiteral("Subject"), QStringLiteral("Message"));
    QVERIFY(staleId > 0);
    ApiResult stale;
    stale.stale = true;
    finish(&api, staleId, stale);
    // A superseded request can never complete. The operation has to end here,
    // otherwise the service stays busy forever and rejects every later
    // request.
    QVERIFY(!services.isBusy());
    QCOMPARE(services.lastErrorCode(), QStringLiteral("stale_response"));
    QVERIFY(!services.lastError().isEmpty());

    // A late result for the superseded request is not applied.
    ApiResult success;
    success.ok = true;
    success.data = {{QStringLiteral("id"), QStringLiteral("ticket-late")}};
    finish(&api, staleId, success);
    QVERIFY(!services.isBusy());
    QVERIFY(services.lastTicket().isEmpty());
    api.cancelAll();
}

QTEST_GUILESS_MAIN(AccountServicesIntegrationTest)
#include "account_services_integration.moc"
