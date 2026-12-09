#pragma once

#include <QObject>

#include "core/SessionController.h"

class SessionControllerIntegrationTest final : public QObject
{
    Q_OBJECT

    void establishController(SessionController &controller,
                             SessionController::State state = SessionController::State::Generating);

private slots:
    void restCredentialReadinessAndCleanup();
    void reconnectRotatesCredentialOnSameIntent();
    void staleIntentAndOutOfOrderEvents();
    void reconnectExhaustionIsTerminal();
    void billingAndMaintenanceErrors();
    void firstFrameWatchdog();
    void idleAndTeardownRaces();
    void promptReferenceValidationAndQmlApi();
    void hiddenAndSuspendedLifecycleDiffer();
    void startDefersUntilResumeWhenSuspended();
    void resumeRotatesCredentialForSameIntent();
    void suspensionCancelsPendingRestRequests();
    void lateRestResponsesAreContained();
    void terminalRotationErrorsDoNotRetry();
    void idleTimeoutReentrancy();
    void duplicateEndRequestsAreSuppressed();
    void startSessionReentrancyIsSerialized();
    void rotationCompletionReconnectIsSerialized();
    void initialCompletionSuspendResumeIsSerialized();
    void rotationCompletionRestartIsSerialized();
    void rotationStartStopRestartPreservesNewSession();
    void rotationTimeoutReplacementIsNotCancelled();
    void hiddenIdleRestartKeepsConfirmation();
    void rotationCannotChangeSelection();
    void untrustedRealtimeUrlRejected();
    void sameOriginRealtimeUrlAccepted();
    void handshakeExpiryRotatesCredentialBeforeExpiry();
    void absentHandshakeExpiryCreatesNoTimer();
    void handshakeRotationDuringDialIsDeferred();
    void dialedRealtimeUrlForwardsModelOnce();
};
