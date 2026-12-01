import QtQuick

ModelAboutPanel {
    id: root

    readonly property var registry: content.registry

    modelFamily: "lucy-restyle"
    family: root.registry
    headline: root.registry.aboutHeadline
    description: root.registry.aboutDescription
    aboutClips: root.registry.media.aboutClips

    RestyleRegistry {
        id: content
    }
}
