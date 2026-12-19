#pragma once

#include <QObject>

class BillingModelIntegrationTest final : public QObject
{
    Q_OBJECT

private slots:
    void init();
    void serverDataAndLedgerMapping();
    void providerCheckoutAndCustomValidation_data();
    void providerCheckoutAndCustomValidation();
    void flutterwaveOrderRequiresCardFields();
    void duplicateCreateAndCheckoutSignals();
    void verifyProvisionsOnlyAtTerminalState();
    void terminalOutcomes_data();
    void terminalOutcomes();
    void cancelStopsPollingAndAllowsNewOrder();
    void creatingOrderIsNotCancellable();
    void pollingIsSingleFlightAndBounded();
    void restoredOrderResumesAndDeepLinkVerifies();
    void paymentFailuresRemainRecoverable();
    void orderSecretsAreNeverStoredOrExposed();
    void externalBalanceUpdateSupersedesInFlightSnapshot();
    void externalCatalogUpdateSupersedesInFlightSnapshot();
    void catalogWithoutUsableCurrencyStillLoads();
    void selectionFollowsTheServerCatalog();
    void deepLinkReferenceIsValidated();
    void checkoutSignalIsEmittedOncePerOrder();
    void createResponseWithoutOrderIdIsRejected();
    void serverReferenceIsValidatedBeforeStorage();
    void shutdownCancelsWithoutLateSignals();
};
