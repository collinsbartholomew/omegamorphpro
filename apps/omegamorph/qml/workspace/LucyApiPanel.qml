import QtQuick

ModelApiPanel {
    id: root

    readonly property var familyDefinition: content.registry

    modelFamily: "lucy"
    registry: root.familyDefinition.versions
    realtimeExamples: root.familyDefinition.media.realtimeExamples

    LucyRegistry {
        id: content
    }
}
