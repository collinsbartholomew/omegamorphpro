import QtQuick

ModelAboutPanel {
    id: root

    readonly property var registry: content.registry

    modelFamily: "lucy-vton"
    family: root.registry
    headline: root.registry.aboutHeadline
    description: root.registry.aboutDescription
    aboutClips: root.registry.media.aboutClips

    TryOnRegistry {
        id: content
    }
}
