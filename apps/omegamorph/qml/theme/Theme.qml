pragma Singleton
import QtQuick

QtObject {
    id: root

    readonly property string fontFamilyBody: "Maple Mono"
    readonly property string fontFamilyMono: "Maple Mono"
    readonly property int fontWeightRegular: Font.Normal
    readonly property int fontWeightNormal: root.fontWeightRegular
    readonly property int fontWeightMedium: Font.Medium
    readonly property int fontWeightSemibold: Font.DemiBold
    readonly property int fontWeightBold: Font.Bold

    readonly property int fontSizeHero: 56
    readonly property int fontSizeHeroCompact: 42
    readonly property int fontSizeDisplay: 32
    readonly property int fontSizeHeadline: 24
    readonly property int fontSizeHeading: 20
    readonly property int fontSizeTitle: 17
    readonly property int fontSizeBodyLarge: 15
    readonly property int fontSizeBody: 14
    readonly property int fontSizeSmall: 13
    readonly property int fontSizeCaption: 11
    readonly property int fontSizeMicro: 10
    readonly property int fontSizeMono: 12
    readonly property int fontSizeMonoSmall: 11

    readonly property int lineHeightHero: 60
    readonly property int lineHeightHeroCompact: 48
    readonly property int lineHeightDisplay: 38
    readonly property int lineHeightHeadline: 32
    readonly property int lineHeightHeading: 28
    readonly property int lineHeightTitle: 28
    readonly property int lineHeightBodyLarge: 24
    readonly property int lineHeightBody: 20
    readonly property int lineHeightSmall: 16
    readonly property int lineHeightCaption: 16
    readonly property int lineHeightMicro: 14
    readonly property int lineHeightMono: 20
    readonly property int lineHeightMonoSmall: 16
    readonly property real leadingTight: 1.25
    readonly property real leadingSnug: 1.375
    readonly property real leadingNormal: 1.5
    readonly property real leadingRelaxed: 1.625
    readonly property real trackingDisplay: -1.0
    readonly property real trackingTight: -0.4
    readonly property real trackingWide: 0.4
    readonly property real trackingWider: 0.8
    readonly property real trackingWidest: 1.6
    readonly property real trackingCaption: 0.6

    readonly property font fontHero: Qt.font({ family: root.fontFamilyBody, pixelSize: root.fontSizeHero, weight: root.fontWeightBold, letterSpacing: root.trackingDisplay })
    readonly property font fontHeroCompact: Qt.font({ family: root.fontFamilyBody, pixelSize: root.fontSizeHeroCompact, weight: root.fontWeightBold, letterSpacing: root.trackingTight })
    readonly property font fontDisplay: Qt.font({ family: root.fontFamilyBody, pixelSize: root.fontSizeDisplay, weight: root.fontWeightBold })
    readonly property font fontHeadline: Qt.font({ family: root.fontFamilyBody, pixelSize: root.fontSizeHeadline, weight: root.fontWeightBold })
    readonly property font fontHeading: Qt.font({ family: root.fontFamilyBody, pixelSize: root.fontSizeHeading, weight: root.fontWeightBold })
    readonly property font fontTitle: Qt.font({ family: root.fontFamilyBody, pixelSize: root.fontSizeTitle, weight: root.fontWeightBold })
    readonly property font fontBodyLarge: Qt.font({ family: root.fontFamilyBody, pixelSize: root.fontSizeBodyLarge, weight: root.fontWeightRegular })
    readonly property font fontBody: Qt.font({ family: root.fontFamilyBody, pixelSize: root.fontSizeBody, weight: root.fontWeightRegular })
    readonly property font fontStrong: Qt.font({ family: root.fontFamilyBody, pixelSize: root.fontSizeBody, weight: root.fontWeightMedium })
    readonly property font fontButton: Qt.font({ family: root.fontFamilyBody, pixelSize: root.fontSizeBody, weight: root.fontWeightMedium })
    readonly property font fontLabel: Qt.font({ family: root.fontFamilyBody, pixelSize: root.fontSizeSmall, weight: root.fontWeightBold, letterSpacing: root.trackingWidest })
    readonly property font fontSmall: Qt.font({ family: root.fontFamilyBody, pixelSize: root.fontSizeSmall, weight: root.fontWeightRegular })
    readonly property font fontCaption: Qt.font({ family: root.fontFamilyBody, pixelSize: root.fontSizeCaption, weight: root.fontWeightMedium, letterSpacing: root.trackingCaption })
    readonly property font fontMicro: Qt.font({ family: root.fontFamilyBody, pixelSize: root.fontSizeMicro, weight: root.fontWeightMedium })
    readonly property font fontMono: Qt.font({ family: root.fontFamilyMono, pixelSize: root.fontSizeMono, weight: root.fontWeightRegular })
    readonly property font fontMonoLarge: Qt.font({ family: root.fontFamilyMono, pixelSize: root.fontSizeBody, weight: root.fontWeightRegular })
    readonly property font fontMonoSmall: Qt.font({ family: root.fontFamilyMono, pixelSize: root.fontSizeMonoSmall, weight: root.fontWeightRegular })
    readonly property font fontMonoTiny: Qt.font({ family: root.fontFamilyMono, pixelSize: root.fontSizeMicro, weight: root.fontWeightRegular })

    readonly property real disabledOpacity: 0.5
    readonly property real inactiveOpacity: 0.64
    readonly property real hoverOpacity: 0.08
    readonly property real pressedOpacity: 0.12
    readonly property real focusOpacity: 1.0
    readonly property real contrastTextMinimum: 4.5
    readonly property real contrastLargeTextMinimum: 3.0
    readonly property real contrastUiMinimum: 3.0

    readonly property int zBase: 0
    readonly property int zUnder: -1
    readonly property int zRaised: 1
    readonly property int zSticky: 20
    readonly property int zHeader: 30
    readonly property int zSidebar: 40
    readonly property int zDrawer: 100
    readonly property int zScrim: 150
    readonly property int zPopover: 200
    readonly property int zSheet: 250
    readonly property int zDialog: 300
    readonly property int zToast: 400
    readonly property int zTooltip: 500
    readonly property int zLock: 960
    readonly property int zTitleBar: 210
    readonly property int zNotificationCenter: 145
    readonly property int zPip: 13

    // Honeycomb field geometry, ported from
    // apps/livemorph/qml/theme/Theme.qml:133-135 and :68-69.
    readonly property int honeycombCell: 32
    readonly property int honeycombCellLg: 52
    readonly property real honeycombLineWidth: 1.0
    readonly property real honeycombBgOpacity: 0.5
    readonly property real honeycombIdleOpacity: 0.8
}
