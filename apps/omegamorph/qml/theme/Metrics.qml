pragma Singleton
import QtQuick

QtObject {
    id: root

    readonly property int spacingNone: 0
    readonly property int spacing2xs: 2
    readonly property int spacingXs: 4
    readonly property int spacingSm: 8
    readonly property int spacingMd: 12
    readonly property int spacingLg: 16
    readonly property int spacingXl: 24
    readonly property int spacing2xl: 32
    readonly property int spacing3xl: 48
    readonly property int spacing4xl: 64
    readonly property int spacing5xl: 80
    readonly property int spacing6xl: 96

    readonly property int radiusNone: 0
    readonly property int radiusXs: 0
    readonly property int radiusSm: 2
    readonly property int radiusMd: 2
    readonly property int radiusBase: 2
    readonly property int radiusField: 3
    readonly property int radiusLg: 4
    readonly property int radiusXl: 4
    readonly property int radiusFull: 999
    readonly property int radiusPill: root.radiusFull
    readonly property int inputRadius: root.radiusField

    readonly property int borderWidth: 1
    readonly property int borderWidthStrong: 2
    readonly property int focusRingWidth: 2
    readonly property int focusRingOffset: 2
    readonly property int dividerHeight: 1
    readonly property int scrollBarSize: 8
    readonly property int scrollBarMinSize: 32

    readonly property int iconXs: 12
    readonly property int iconSm: 16
    readonly property int iconMd: 20
    readonly property int iconLg: 24
    readonly property int iconXl: 32
    readonly property int iconSizeXs: root.iconXs
    readonly property int iconSizeSm: root.iconSm
    readonly property int iconSizeMd: root.iconMd
    readonly property int iconSizeLg: root.iconLg
    readonly property int iconSizeXl: root.iconXl
    readonly property real iconStroke: 2.0
    readonly property real iconStrokeStrong: 2.75

    readonly property int controlHeightXs: 24
    readonly property int controlHeightSm: 32
    readonly property int controlHeightMd: 40
    readonly property int controlHeightLg: 48
    readonly property int controlHeight: root.controlHeightMd
    readonly property int controlHeightCompact: root.controlHeightSm
    readonly property int controlHeightComfortable: root.controlHeightMd
    readonly property int controlHeightTouch: root.controlHeightLg
    readonly property int buttonHeightSm: root.controlHeightSm
    readonly property int buttonHeight: root.controlHeightMd
    readonly property int buttonHeightLg: root.controlHeightLg
    readonly property int inputHeightCompact: 36
    readonly property int inputHeight: 44
    readonly property int fieldHeight: root.inputHeight
    readonly property int rowHeightCompact: 36
    readonly property int rowHeight: 44
    readonly property int listItemHeight: root.controlHeightMd
    readonly property int tabHeight: root.controlHeightMd
    readonly property int chipHeight: 28
    readonly property int badgeHeight: 20
    readonly property int avatarSizeSm: 24
    readonly property int avatarSizeMd: 32
    readonly property int avatarSizeLg: 40
    readonly property int avatarSizeTrigger: 28
    readonly property int switchWidth: 40
    readonly property int switchHeight: 24
    readonly property int checkBoxSize: 20
    readonly property int radioButtonSize: 20

    readonly property int controlPaddingCompact: 12
    readonly property int controlPadding: 16
    readonly property int controlPaddingTouch: 20
    readonly property int fieldPaddingHorizontal: 16
    readonly property int cardPaddingCompact: 16
    readonly property int cardPadding: 24
    readonly property int pagePaddingMobile: 16
    readonly property int pagePadding: 24
    readonly property int pagePaddingWide: 32
    readonly property int sectionGap: 32
    readonly property int contentGap: 24

    readonly property int headerHeight: 48
    readonly property int toolbarHeight: 48
    readonly property int footerHeight: 40
    readonly property int sidebarWidth: 198
    // Original rail: --sidebar-width-icon 4rem.
    readonly property int sidebarCollapsedWidth: 48
    readonly property int drawerWidth: 384
    readonly property int drawerWidthCompact: 288
    readonly property int drawerWidthWide: 480
    readonly property int dialogWidthSmall: 384
    readonly property int dialogWidth: 448
    readonly property int dialogWidthLarge: 672
    readonly property int toastWidth: 384
    readonly property int tooltipMaxWidth: 320
    readonly property int mobileBreakpoint: 768
    readonly property int tabletBreakpoint: 1024
    readonly property int desktopBreakpoint: 1280
    readonly property int wideBreakpoint: 1536
    readonly property int breakpointSm: 640
    readonly property int breakpointMd: root.mobileBreakpoint
    readonly property int breakpointLg: root.tabletBreakpoint
    readonly property int breakpointXl: root.desktopBreakpoint
    readonly property int breakpoint2xl: root.wideBreakpoint
    readonly property int narrowBreakpoint: root.mobileBreakpoint
    readonly property int contentWidthNarrow: 448
    readonly property int contentWidth: 768
    readonly property int contentWidthWide: 1152
    readonly property int contentMaxWidth: 1280
    readonly property int videoWidth: 1280
    readonly property int videoHeight: 720
    readonly property real videoAspectRatio: 16.0 / 9.0

    readonly property int windowWidth: 1280
    readonly property int windowHeight: 800
    readonly property int windowMinWidth: 1024
    readonly property int windowMinHeight: 640
    readonly property int mobileWindowMinWidth: 320
    readonly property int mobileWindowMinHeight: 568

    readonly property int minimumTargetSize: 24
    readonly property int minimumTouchTarget: 44
    readonly property int touchTargetMin: root.minimumTouchTarget
    readonly property int touchTargetSize: 48
    readonly property int desktopTargetMin: 32
    readonly property int keyboardFocusWidth: root.focusRingWidth
    readonly property int keyboardFocusOffset: root.focusRingOffset

    readonly property int borderWidthStrong2: 3
    readonly property int scrollBarThumbWidth: 6
    readonly property int scrollBarThumbWidthThin: 4
    readonly property int menuWidth: 256
    readonly property int menuItemHeight: 56
    readonly property int comparisonSliderWidth: 400
    readonly property int comparisonSliderMinHeight: 160
    readonly property int accentDotSize: 34
    readonly property int fieldWidth: 220
    readonly property int emptyStateHeight: 96
    readonly property int placeholderHeight: 144
    readonly property int presetThumbnailSize: 112
    readonly property int multiSelectWidth: 320
    readonly property int checkIndicatorSize: 18
    readonly property int videoPreviewWidth: 640
    readonly property int videoPreviewHeight: 360
    readonly property int watermarkChipHeight: 22
    readonly property int presetPreviewWidth: 128
    readonly property int presetPreviewHeight: 72
    readonly property int referenceImageSize: 256
    readonly property int clipPreviewWidth: 393
    readonly property int clipPreviewHeight: 222
    readonly property int apiParamColumnWidth: 150
    readonly property int apiTypeColumnWidth: 110
    readonly property int apiNarrowColumnWidth: 80
}
