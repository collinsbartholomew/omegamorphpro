#pragma once

#include <QObject>

class ModelRegistryIntegrationTest final : public QObject
{
    Q_OBJECT

private slots:
    void versions_and_defaults();
    void keys_and_aliases();
    void rates_and_capabilities();
    void billing_rates_follow_bootstrap_values();
    void media_and_resource_paths();
    void bootstrap_and_prompt_validation();
};
