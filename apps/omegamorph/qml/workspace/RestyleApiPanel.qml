import QtQuick

ModelApiPanel {
    id: root

    readonly property var familyDefinition: content.registry

    modelFamily: "lucy-restyle"
    registry: root.familyDefinition.versions
    modelVersion: root.familyDefinition.defaultRealtimeVersion
    realtimeExamples: root.familyDefinition.media.realtimeExamples

    RestyleRegistry {
        id: content
    }
}
