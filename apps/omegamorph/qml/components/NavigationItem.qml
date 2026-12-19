import OmegaMorph
import QtQuick
import QtQuick.Controls
import QtQuick.Shapes

AbstractButton {
    id: root

    property string title: ""
    property string collapsedTitle: ""
    property string iconName: ""
    property bool active: false
    property bool collapsed: false
    property bool compact: false
    property bool mobile: false
    readonly property color foregroundColor: root.active || root.hovered || root.activeFocus ? Colors.foreground : Colors.mutedForeground
    readonly property int iconPixelSize: root.collapsed ? Metrics.iconMd : Metrics.iconSm
    readonly property real iconViewSize: root.iconName === "studio" ? 24 : root.iconName === "billing" ? 14 : root.iconName === "documentation" ? 12 : 16.3
    readonly property real iconScale: root.iconPixelSize / root.iconViewSize
    readonly property string fillPath: root.fillPathForIcon(root.iconName)
    readonly property string strokePath: root.strokePathForIcon(root.iconName)

    function fillPathForIcon(icon) {
        if (icon === "home")
            return "M2.23682 12.2775V5.81221C2.23682 5.58473 2.28795 5.36922 2.39023 5.16568C2.4925 4.96214 2.63343 4.79452 2.81301 4.66282L7.13443 1.43017C7.38652 1.2386 7.67461 1.14282 7.99872 1.14282C8.32283 1.14282 8.61092 1.2386 8.863 1.43017L13.1844 4.66282C13.3645 4.79452 13.5057 4.96214 13.6079 5.16568C13.7102 5.36922 13.7611 5.58473 13.7606 5.81221V12.2775C13.7606 12.6726 13.6195 13.011 13.3371 13.2926C13.0548 13.5742 12.7158 13.7147 12.3201 13.7142H9.43919C9.23513 13.7142 9.06419 13.6453 8.92639 13.5074C8.78858 13.3694 8.71944 13.1989 8.71896 12.9959V9.40405H7.27848V12.9959C7.27848 13.1994 7.20934 13.3701 7.07105 13.5081C6.93277 13.646 6.76183 13.7147 6.55824 13.7142H3.67729C3.28116 13.7142 2.94217 13.5737 2.66032 13.2926C2.37846 13.0114 2.2373 12.6731 2.23682 12.2775Z"
        if (icon === "lucy")
            return "M16.0495 13.166V11.6029L14.993 11.5341C14.9351 11.3351 14.8555 11.1433 14.7578 10.966L15.4561 10.17L14.3525 9.06645L13.5565 9.76477C13.3756 9.66708 13.1874 9.58748 12.9848 9.52959L12.9161 8.47305H11.3566L11.2878 9.52959C11.0888 9.58748 10.8971 9.66708 10.7161 9.76477L9.92012 9.06645L8.81654 10.17L9.51487 10.966C9.41717 11.147 9.33757 11.3351 9.27968 11.5341L8.22315 11.6029V13.1623L9.27968 13.2311C9.33757 13.4301 9.41717 13.6219 9.51487 13.7992L8.81654 14.5952L9.92012 15.6988L10.7161 15.0004C10.8971 15.0981 11.0852 15.1777 11.2842 15.2356L11.353 16.2922H12.9124L12.9812 15.2356C13.1802 15.1777 13.372 15.0981 13.5529 15.0004L14.3489 15.6988L15.4525 14.5952L14.7541 13.7992C14.8518 13.6182 14.9314 13.4301 14.9893 13.2311L16.0459 13.1623L16.0495 13.166ZM12.1345 13.3867C11.5809 13.3867 11.1322 12.938 11.1322 12.3844C11.1322 11.8308 11.5809 11.3821 12.1345 11.3821C12.6881 11.3821 13.1368 11.8308 13.1368 12.3844C13.1368 12.938 12.6881 13.3867 12.1345 13.3867Z"
        if (icon === "tryon")
            return "M10.3979 8.56387C10.5985 8.56387 10.763 8.72754 10.7631 8.92813C10.7631 9.26892 11.0415 9.54801 11.3822 9.54824C11.7232 9.54824 12.0023 9.26907 12.0023 8.92813C12.0025 8.72754 12.167 8.56387 12.3676 8.56387H12.6957V8.56484C12.7187 8.56435 12.7416 8.56549 12.7641 8.56973L12.8314 8.58926L12.8354 8.59121L14.4721 9.52383L14.5209 9.54824C14.5678 9.57563 14.6083 9.61325 14.6391 9.65859C14.68 9.71904 14.7016 9.79068 14.7016 9.86367V11.5541C14.7016 11.7547 14.5379 11.9192 14.3373 11.9193H13.7172V14.8373C13.717 15.0379 13.5525 15.2016 13.352 15.2016H9.41348C9.21289 15.2016 9.0484 15.0379 9.04824 14.8373V11.9193H8.42813C8.22751 11.9192 8.06387 11.7547 8.06387 11.5541V9.86367C8.0638 9.79065 8.08543 9.71906 8.12637 9.65859C8.16734 9.59812 8.22549 9.55086 8.29336 9.52383L9.93008 8.59121L9.93398 8.58926L10.0014 8.56973C10.0238 8.56563 10.0465 8.56387 10.0697 8.56387H10.3979Z"
        if (icon === "restyle")
            return "M8.25044 11.4807C8.58705 11.2564 9.03219 11.2058 9.38423 11.3528C9.87166 11.5578 10.1815 11.9374 10.228 12.3938C10.2783 12.8581 10.0452 13.3302 9.62349 13.6243C9.24425 13.8873 8.49392 13.9573 7.92134 13.9573C7.65052 13.9573 7.42203 13.9415 7.29048 13.9221V13.9261C7.20553 13.9182 7.13593 13.8568 7.10884 13.7757C7.08565 13.6906 7.10858 13.6013 7.17036 13.5432C7.30579 13.4117 7.68111 13.0554 7.68111 12.6917C7.67734 12.1579 7.87908 11.7283 8.25044 11.4807ZM13.435 6.84988C13.7716 6.51713 14.3171 6.51714 14.6499 6.84988C14.8124 7.01239 14.9018 7.22902 14.9018 7.4573C14.9017 7.68935 14.8123 7.90228 14.6499 8.06473L11.0629 11.6516C11.0204 11.694 10.9626 11.7171 10.9047 11.7171C10.8469 11.7171 10.7891 11.694 10.7465 11.6516L9.8481 10.7532C9.75962 10.6643 9.7596 10.5257 9.8481 10.4368L13.435 6.84988Z"
        if (icon === "api-keys")
            return "M4.8001 1.6001C3.03316 1.6001 1.6001 3.03316 1.6001 4.8001C1.6001 5.9834 2.24481 7.01412 3.2001 7.56781V13.3334L4.8001 14.4001L6.4001 13.3334L5.33343 12.2668L6.4001 11.2001L5.33343 10.1334L6.4001 9.06676V7.56781C7.35538 7.01412 8.0001 5.9834 8.0001 4.8001C8.0001 3.03316 6.56703 1.6001 4.8001 1.6001ZM4.8001 2.66676C5.38943 2.66676 5.86676 3.1441 5.86676 3.73343C5.86676 4.32276 5.38943 4.8001 4.8001 4.8001C4.21076 4.8001 3.73343 4.32276 3.73343 3.73343C3.73343 3.1441 4.21076 2.66676 4.8001 2.66676ZM8.75218 3.2001C8.88871 3.53663 8.98286 3.8945 9.02926 4.26676H13.3334V6.4001H8.74801C8.59068 6.78623 8.38374 7.14676 8.12614 7.46676H13.8668C14.1612 7.46676 14.4001 7.22783 14.4001 6.93343V3.73343C14.4001 3.43903 14.1612 3.2001 13.8668 3.2001H8.75218ZM7.46676 8.53343V9.6001H13.3334V11.7334H7.3751L7.15426 11.9543L6.84176 12.2668L7.15426 12.5793L7.3751 12.8001H13.8668C14.1612 12.8001 14.4001 12.5612 14.4001 12.2668V9.06676C14.4001 8.77236 14.1612 8.53343 13.8668 8.53343H7.46676Z"
        if (icon === "usage")
            return "M8 1.07V1.69C6.9 1.92 6.08 1.54 5.35 1.59L5.09 2.38C4.52 2.65 4.18 2.92 3.85 3.1L3.16 3.85L3.02 4.9L1.88 5.35L1.59 6.35L2.21 7.04L1.07 8L1.6 8.96L1.88 10.65L3.1 10.94L3.16 12.15L4.9 12.77L5.35 14.41L6.67 13.72L8 14.93L9.33 13.72L10.65 14.41L11.1 12.77L12.84 12.15L12.9 10.94L14.12 10.65L14.4 8.96L14.93 8L13.79 7.04L14.41 6.35L14.12 5.35L12.98 4.9L12.84 3.85L12.15 3.1L10.65 2.38L10.35 1.59C9.62 1.54 8.8 1.92 8 1.69ZM8 3.73A4.27 4.27 0 1 0 8 12.27A4.27 4.27 0 0 0 8 3.73ZM6.93 5.87L10.35 7.51C10.67 7.69 10.67 8.31 10.35 8.49L6.93 10.13C6.61 10.29 6.4 10.05 6.4 9.6V6.4C6.4 5.95 6.61 5.71 6.93 5.87Z"
        if (icon === "billing")
            return "M1.86667 2.33325C1.351 2.33325 0.933334 2.75092 0.933334 3.26659V3.73325H13.0667V3.26659C13.0667 2.75092 12.649 2.33325 12.1333 2.33325H1.86667ZM0.933334 5.13325V10.7333C0.933334 11.2489 1.351 11.6666 1.86667 11.6666H12.1333C12.649 11.6666 13.0667 11.2489 13.0667 10.7333V5.13325H0.933334ZM2.33333 6.06659H6.06667V6.53325H2.33333V6.06659Z"
        if (icon === "documentation")
            return "M1.09091 0C0.488182 0 0 0.488182 0 1.09091V10.9091C0 11.5118 0.488182 12 1.09091 12H1.93999C1.75235 11.6776 1.63636 11.3084 1.63636 10.9091V1.09091C1.63636 0.691636 1.75235 0.322364 1.93999 0H1.09091ZM3.81818 0C3.21545 0 2.72727 0.488182 2.72727 1.09091V10.9091C2.72727 11.5118 3.21545 12 3.81818 12H10.9091C11.5118 12 12 11.5118 12 10.9091V3.54545C12 3.40091 11.9427 3.26235 11.8402 3.1598L8.8402 0.159801C8.73765 0.0572557 8.59909 0 8.45455 0H3.81818ZM8.18182 1.03871L10.9613 3.81818H8.72727C8.42618 3.81818 8.18182 3.57382 8.18182 3.27273V1.03871ZM5.45455 6H9.27273C9.57382 6 9.81818 6.24436 9.81818 6.54545C9.81818 6.84655 9.57382 7.09091 9.27273 7.09091H5.45455C5.15345 7.09091 4.90909 6.84655 4.90909 6.54545C4.90909 6.24436 5.15345 6 5.45455 6ZM5.45455 8.18182H8.18182C8.48291 8.18182 8.72727 8.42618 8.72727 8.72727C8.72727 9.02836 8.48291 9.27273 8.18182 9.27273H5.45455C5.15345 9.27273 4.90909 9.02836 4.90909 8.72727C4.90909 8.42618 5.15345 8.18182 5.45455 8.18182Z"
        if (icon === "contact")
            return "M13.4463 6.15376L4.11301 2.30043C3.75987 2.15428 3.37224 2.11239 2.99602 2.1797C2.6198 2.24701 2.27074 2.42071 1.99017 2.68024C1.70961 2.93976 1.50927 3.27425 1.4129 3.64409C1.31652 4.01393 1.32812 4.40364 1.44635 4.76709L2.47301 8.00043L1.41968 11.2338C1.29826 11.5987 1.28462 11.9908 1.3804 12.3633C1.47617 12.7357 1.6773 13.0727 1.95968 13.3338C2.32277 13.6705 2.79787 13.8605 3.29301 13.8671C3.55617 13.8669 3.8167 13.8148 4.05968 13.7138L13.4263 9.86043C13.7911 9.70872 14.1028 9.45237 14.3221 9.12372C14.5413 8.79506 14.6583 8.40884 14.6583 8.01376C14.6583 7.61868 14.5413 7.23246 14.3221 6.9038C14.1028 6.57515 13.7911 6.3188 13.4263 6.16709L13.4463 6.15376ZM3.57301 12.4671C3.45541 12.5156 3.32639 12.5295 3.20117 12.507C3.07596 12.4846 2.95978 12.4268 2.86635 12.3404C2.77834 12.2563 2.71504 12.1497 2.6833 12.0322C2.65157 11.9147 2.65263 11.7907 2.68635 11.6738L3.65968 8.66709H12.813L3.57301 12.4671ZM3.65968 7.33376L2.66635 4.35376C2.63263 4.23679 2.63157 4.11283 2.6633 3.9953C2.69504 3.87778 2.75834 3.77119 2.84635 3.68709C2.90909 3.62128 2.98462 3.56899 3.06832 3.53345C3.15201 3.49791 3.24209 3.47986 3.33301 3.48043C3.42238 3.4806 3.5108 3.49874 3.59301 3.53376L12.813 7.33376H3.65968Z"
        return ""
    }

    function strokePathForIcon(icon) {
        if (icon === "studio")
            return "M11 17a4 4 0 0 1-8 0V5a2 2 0 0 1 2-2h4a2 2 0 0 1 2 2Z M16.7 13H19a2 2 0 0 1 2 2v4a2 2 0 0 1-2 2H7 M7 17h.01 M11 8l2.3-2.3a2.4 2.4 0 0 1 3.404.004L18.6 7.6a2.4 2.4 0 0 1 .026 3.434L9.9 19.8"
        if (icon === "lucy" || icon === "tryon")
            return "M12.1 6.1V3.4C12.1 1.8536 10.8464 0.6 9.3 0.6H3.4C1.8536 0.6 0.6 1.8536 0.6 3.4L0.6 9.8C0.6 11.3464 1.8536 12.6 3.4 12.6H5.8 M4.1 8.25237V4.55734C4.1 3.92607 4.79692 3.5435 5.3295 3.88241L8.45606 5.87204C8.96998 6.19908 8.94441 6.95759 8.40964 7.24929L5.28308 8.95468C4.74998 9.24546 4.1 8.85961 4.1 8.25237Z"
        if (icon === "restyle")
            return "M12.1 5.1V3.4C12.1 1.8536 10.8464 0.6 9.3 0.6H3.4C1.8536 0.6 0.6 1.8536 0.6 3.4L0.6 9.8C0.6 11.3464 1.8536 12.6 3.4 12.6H4.6 M4.1 8.25237V4.55734C4.1 3.92607 4.79692 3.5435 5.3295 3.88241L8.45606 5.87204C8.96998 6.19908 8.94441 6.95759 8.40964 7.24929L5.28308 8.95468C4.74998 9.24546 4.1 8.85961 4.1 8.25237Z"
        return ""
    }

    implicitWidth: root.collapsed ? Metrics.sidebarCollapsedWidth : Metrics.sidebarWidth - Metrics.spacingXl
    implicitHeight: root.collapsed ? Metrics.sidebarCollapsedWidth + Metrics.spacingXs
            : root.mobile || Platform.mobile ? Metrics.minimumTouchTarget
            : root.compact ? Metrics.desktopTargetMin : Metrics.rowHeightCompact + Metrics.spacing2xs
    width: implicitWidth
    height: implicitHeight
    hoverEnabled: true
    focusPolicy: Qt.StrongFocus
    checkable: false
    checked: root.active
    Accessible.role: Accessible.Button
    Accessible.name: root.title
    Accessible.checked: root.active
    Accessible.selectable: true
    Accessible.selected: root.active
    Keys.onReturnPressed: function(event) {
        if (!event.isAutoRepeat && root.enabled)
            root.clicked();
        event.accepted = root.enabled;
    }
    Keys.onEnterPressed: function(event) {
        if (!event.isAutoRepeat && root.enabled)
            root.clicked();
        event.accepted = root.enabled;
    }

    background: Rectangle {
        radius: root.compact && !root.collapsed ? Metrics.radiusBase : Metrics.radiusMd
        color: root.active ? Colors.sidebarAccent
                : root.down ? Colors.blackPressedMuted
                : root.hovered ? Colors.blackHoverMuted : Colors.transparent
        border.width: root.activeFocus ? Metrics.borderWidth : 0
        border.color: Colors.mutedForeground
    }

    contentItem: Item {
        implicitWidth: root.implicitWidth
        implicitHeight: root.implicitHeight

        Shape {
            id: glyph

            width: root.iconPixelSize
            height: root.iconPixelSize
            x: root.collapsed ? (parent.width - width) / 2 : Metrics.spacingMd
            y: root.collapsed ? Metrics.spacingSm : (parent.height - height) / 2
            asynchronous: false
            vendorExtensionsEnabled: false
            Accessible.ignored: true

            ShapePath {
                scale: Qt.size(root.iconScale, root.iconScale)
                strokeColor: Colors.transparent
                fillColor: root.fillPath.length > 0 ? root.foregroundColor : Colors.transparent
                fillRule: ShapePath.OddEvenFill
                PathSvg { path: root.fillPath }
            }

            ShapePath {
                scale: Qt.size(root.iconScale, root.iconScale)
                strokeColor: root.strokePath.length > 0 ? root.foregroundColor : Colors.transparent
                strokeWidth: root.iconName === "studio" ? Metrics.iconStrokeStrong : Metrics.iconStroke
                fillColor: Colors.transparent
                capStyle: ShapePath.RoundCap
                joinStyle: ShapePath.RoundJoin
                PathSvg { path: root.strokePath }
            }
        }

        Text {
            x: root.collapsed ? 0
                              : Metrics.spacingMd + root.iconPixelSize
                                + (root.compact ? Metrics.spacingSm : Metrics.spacingMd)
            y: root.collapsed ? Metrics.spacing2xl : 0
            width: root.collapsed ? parent.width : parent.width - x - (root.compact ? Metrics.spacingMd : Metrics.spacingXs)
            height: root.collapsed ? Metrics.spacingMd : parent.height
            text: root.collapsed && root.collapsedTitle.length > 0 ? root.collapsedTitle : root.title
            color: root.foregroundColor
            font.family: Theme.fontFamilyBody
            font.pixelSize: root.collapsed ? Theme.fontSizeMicro : Theme.fontSizeBody
            font.weight: root.active && !root.collapsed ? Theme.fontWeightMedium : Theme.fontWeightRegular
            horizontalAlignment: root.collapsed ? Text.AlignHCenter : Text.AlignLeft
            verticalAlignment: Text.AlignVCenter
            elide: Text.ElideRight
            Accessible.ignored: true
            textFormat: Text.PlainText
        }
    }
}
