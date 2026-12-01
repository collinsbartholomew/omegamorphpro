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
};
