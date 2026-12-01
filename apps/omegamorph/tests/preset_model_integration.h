#pragma once

#include <QByteArray>
#include <QObject>
#include <QString>
#include <QTemporaryDir>

#include <memory>

class PresetModelIntegration : public QObject
{
    Q_OBJECT

private slots:
    void init();
    void cleanup();

    void builtinsAreExactAndImmutable();
    void createEditFoldersFavoritesAndReload();
    void searchAndFilters();
    void versionsRollbackAndRetention();
    void malformedStoresRecover_data();
    void malformedStoresRecover();
    void duplicateIdsAndVersionsAreRecovered();
    void builtinImmutabilityAndErrors();
    void serverReconciliationKeepsLocalAndServerSeparate();
    void persistenceIsAtomicAndIdempotent();
    void failedReloadKeepsCurrentLibrary();
    void selectionDebounceCoalescesAndSurvivesRestart();
    void folderStateSurvivesRestartChurn();
    void restartChurnSurvivesInterleavedCorruption();
    void applicationScopeSelectionDoesNotLeak();

private:
    QString storePath() const;
    QByteArray readStore() const;
    void writeStore(const QByteArray &bytes) const;

    std::unique_ptr<QTemporaryDir> m_temporary;
    QByteArray m_previousDataHome;
    QByteArray m_previousConfigHome;
    bool m_hadDataHome = false;
    bool m_hadConfigHome = false;
};
