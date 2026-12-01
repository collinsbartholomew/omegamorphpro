#pragma once

#include <QObject>
#include <QThread>
#include <utility>

namespace LiveMorphThreading {
inline void detachThread(QThread *thread)
{
    thread->setParent(nullptr);
    QObject::connect(thread, &QThread::finished, thread, &QObject::deleteLater);
    if (!thread->isRunning())
        thread->deleteLater();
}

inline bool stopThread(QThread *&thread, unsigned long timeoutMs)
{
    QThread *stopping = std::exchange(thread, nullptr);
    if (!stopping)
        return true;
    if (QThread::currentThread() == stopping) {
        stopping->quit();
        detachThread(stopping);
        return false;
    }
    if (stopping->isRunning()) {
        stopping->quit();
        if (!stopping->wait(timeoutMs)) {
            detachThread(stopping);
            return false;
        }
    }
    delete stopping;
    return true;
}
}
