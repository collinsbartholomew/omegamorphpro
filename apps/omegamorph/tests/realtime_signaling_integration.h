#pragma once

#include <QObject>

class RealtimeSignalingIntegrationTest : public QObject
{
    Q_OBJECT

private slots:
    void connectForwardsCredentialModelDimensionsAndState();
    void promptAndImageUseLiveKitDriver();
    void captureAndRemoteFramesAreLatestWins();
    void captureContinuesWhilePromptIsBlocked();
    void staleDriverCallbacksAreSuppressed();
    void disconnectAndDestructionAreIdempotent();
};
