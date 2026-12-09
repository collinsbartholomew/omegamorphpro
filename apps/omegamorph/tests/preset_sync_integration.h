#pragma once

#include <QObject>

class PresetSyncIntegrationTest final : public QObject
{
    Q_OBJECT

private slots:
    void refresh_reconciles_characters();
    void create_update_delete_lifecycle();
    void failure_retry_and_cancellation();
    void wrapped_character_envelope_loopback();
    void persistence_failures_are_not_acknowledged();
    void mismatched_update_response_cannot_mutate_another_preset();
    void model_and_api_destruction_cancel_jobs();
    void retry_preserves_server_id_and_bounded_attempts();
};
