import QtQuick

ModelApiPanel {
    id: root

    readonly property var familyDefinition: content.registry

    modelFamily: "lucy-vton"
    registry: root.familyDefinition.versions
    realtimeExamples: root.familyDefinition.media.realtimeExamples

    TryOnRegistry {
        id: content
    }
}
