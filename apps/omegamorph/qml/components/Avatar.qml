import OmegaMorph
import QtQuick
import QtQuick.Controls

Rectangle {
    id: root

    property var profile: Auth.profile
    property string name: ""
    property string email: ""
    property string imageUrl: ""
    readonly property string profileName: valueFromProfile(["display_name", "displayName", "name", "full_name"])
    readonly property string profileEmail: valueFromProfile(["email"])
    readonly property string profileImageUrl: valueFromProfile(["avatar_url", "avatarUrl", "image", "imageUrl"])
    readonly property string resolvedName: root.name.length > 0 ? root.name : root.profileName
    readonly property string resolvedEmail: root.email.length > 0 ? root.email : root.profileEmail
    readonly property string resolvedImageUrl: root.imageUrl.length > 0 ? root.imageUrl : root.profileImageUrl
    readonly property string displayName: root.resolvedName.length > 0 ? root.resolvedName : qsTr("User")
    readonly property string initials: makeInitials(root.resolvedName, root.resolvedEmail)

    objectName: "avatar"
    implicitWidth: 28
    implicitHeight: 28
    width: implicitWidth
    height: implicitHeight
    radius: width / 2
    color: Qt.alpha(Colors.primary, 0.1)
    clip: true

    Accessible.ignored: true

    function valueFromProfile(keys) {
        if (root.profile === null || root.profile === undefined)
            return "";
        for (let index = 0; index < keys.length; ++index) {
            const value = root.profile[keys[index]];
            if (value !== null && value !== undefined && String(value).trim().length > 0)
                return String(value).trim();
        }
        return "";
    }

    function makeInitials(name, email) {
        const trimmedName = String(name).trim();
        if (trimmedName.length > 0) {
            const parts = trimmedName.split(/\s+/);
            let value = "";
            for (let index = 0; index < parts.length && value.length < 2; ++index) {
                if (parts[index].length > 0)
                    value += parts[index].charAt(0);
            }
            return value.toUpperCase();
        }
        const trimmedEmail = String(email).trim();
        return trimmedEmail.length > 0 ? trimmedEmail.charAt(0).toUpperCase() : "U";
    }

    Image {
        id: image

        anchors.fill: parent
        source: root.resolvedImageUrl
        asynchronous: true
        cache: true
        fillMode: Image.PreserveAspectCrop
        smooth: true
        sourceSize.width: 72
        sourceSize.height: 72
        visible: status === Image.Ready

        Accessible.ignored: true
    }

    Text {
        anchors.centerIn: parent
        visible: !image.visible
        text: root.initials
        color: Colors.primary
        font.family: Theme.fontFamilyBody
        font.pixelSize: root.width <= 16 ? 8 : 14
        font.weight: Font.Medium

        Accessible.ignored: true
    }
}
