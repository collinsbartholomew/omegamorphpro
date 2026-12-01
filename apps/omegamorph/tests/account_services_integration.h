#pragma once

#include <QObject>

class AccountServicesIntegrationTest final : public QObject
{
    Q_OBJECT

private slots:
    void support_validation_and_success();
    void profile_export_and_delete();
    void failures_and_stale_results();
};
