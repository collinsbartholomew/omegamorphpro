import QtQuick
import QtTest
import OmegaMorph

TestCase {
    id: root

    name: "ParityHome"
    visible: true
    width: 1280
    height: 800

    Component { id: spyComp; SignalSpy {} }
    Component { id: documentComponent; TextEdit { visible: false } }

    readonly property string homePageSource: "../../qml/pages/HomePage.qml"
    readonly property string showcaseSource: "../../qml/home/HeroShowcase.qml"
    readonly property string footerSource: "../../qml/home/HomeFooter.qml"
    readonly property string modelCardSource: "../../qml/home/ModelCard.qml"
    readonly property string thumbnailSource: "../../qml/home/VariationThumbnail.qml"

    // Every home source this lane owns; the contracts below are asserted
    // against these files by relative path so a missing or unloadable file
    // fails here instead of silently disappearing from the shell.
    readonly property var laneSources: [
        "pages/HomePage.qml",
        "home/HeroShowcase.qml",
        "home/HomeFooter.qml",
        "home/ModelCard.qml",
        "home/VariationThumbnail.qml"
    ]

    function readDocument(url) {
        const editor = createTemporaryObject(documentComponent, root)
        editor.textDocument.source = url
        tryVerify(function() { return editor.textDocument.status === 2 || editor.textDocument.status === 5 }, 2000)
        const result = { status: editor.textDocument.status, text: editor.text }
        editor.destroy()
        return result
    }

    // Removes comments while preserving the line numbering of the source.
    function withoutComments(text) {
        let result = text.replace(/\/\*[\s\S]*?\*\//g, function (match) {
            return match.replace(/[^\n]/g, "")
        })
        result = result.replace(/\/\/[^\n]*/g, "")
        return result
    }

    function init() {
        App.currentRoute = "/"
        App.currentModel = ""
        App.currentSurface = "realtime"
        App.currentVersion = "lucy-2.6"
        App.activeDialog = ""
        App.dialogData = null
        App.lastDialogData = null
        App.mobileSidebarOpen = false
        App.maintenanceMode = false
        App.notifications = []
        App.navigatedRoutes = []
        App.openedDialogs = []
        App.windowWidth = 1280
        App.windowHeight = 800
        Platform.mobile = false
        Platform.safeAreaInsets = ({ top: 0, right: 0, bottom: 0, left: 0 })
    }

    function cleanup() {
        App.activeDialog = ""
        App.dialogData = null
        App.mobileSidebarOpen = false
        Platform.mobile = false
    }

    function createLane(source, parent, properties) {
        const component = Qt.createComponent(source)
        compare(component.status, Component.Ready, source + ": " + String(component.errorString()))
        if (component.status !== Component.Ready)
            return null
        const item = properties === undefined ? createTemporaryObject(component, parent)
                                               : createTemporaryObject(component, parent, properties)
        verify(item !== null, source + ": object creation failed")
        return item
    }

    function click(item) {
        waitForRendering(item)
        mouseClick(item)
    }

    function pressKeyOn(item, key, modifiers) {
        item.forceActiveFocus(Qt.TabFocusReason)
        tryVerify(function() { return item.activeFocus }, 1000)
        keyClick(key, modifiers === undefined ? Qt.NoModifier : modifiers)
    }

    function findByObjectName(item, name) {
        if (item === null || item === undefined)
            return null
        if (item.objectName === name)
            return item
        const entries = item.children !== undefined ? item.children : []
        for (let index = 0; index < entries.length; ++index) {
            const found = root.findByObjectName(entries[index], name)
            if (found !== null)
                return found
        }
        return null
    }

    function findByAccessibleName(item, name) {
        if (item === null || item === undefined)
            return null
        if (item.Accessible !== undefined && item.Accessible !== null && item.Accessible.name === name)
            return item
        const entries = item.children !== undefined ? item.children : []
        for (let index = 0; index < entries.length; ++index) {
            const found = root.findByAccessibleName(entries[index], name)
            if (found !== null)
                return found
        }
        return null
    }

    function collectType(item, typeName, found) {
        if (item === null || item === undefined)
            return
        if (String(item).indexOf(typeName) >= 0)
            found.push(item)
        const entries = item.children !== undefined ? item.children : []
        for (let index = 0; index < entries.length; ++index)
            root.collectType(entries[index], typeName, found)
    }

    function itemsOfType(item, typeName) {
        const found = []
        root.collectType(item, typeName, found)
        return found
    }

    function useCaseTabs(showcase) {
        const buttons = root.itemsOfType(showcase, "Button_QMLTYPE")
        const tabs = []
        for (let index = 0; index < buttons.length; ++index) {
            if (buttons[index].Accessible !== undefined && buttons[index].Accessible !== null
                    && buttons[index].Accessible.role === Accessible.PageTab)
                tabs.push(buttons[index])
        }
        return tabs
    }

    function collectTexts(item, found) {
        if (item === null || item === undefined)
            return
        if (item.text !== undefined && String(item.text).length > 0)
            found.push(String(item.text))
        const entries = item.children !== undefined ? item.children : []
        for (let index = 0; index < entries.length; ++index)
            root.collectTexts(entries[index], found)
    }

    function textsOf(item) {
        const found = []
        root.collectTexts(item, found)
        return found
    }

    // Media assets are unavailable under qmltestrunner, so the showcase's own
    // failure handlers advance the cycle on their own; reset the state machine
    // to a deterministic point before driving it by hand.
    function resetShowcase(showcase, playing) {
        verify(showcase !== null)
        if (showcase === null)
            return
        // The bundled hero media is not in the test resource tree, so the
        // player reports an error for every source and the failure handlers
        // advance the cycle on their own. Detaching the player (an empty
        // source is a silent no-op) freezes the state machine so the
        // contracts below can be driven deterministically by hand.
        showcase.player.source = ""
        showcase.failedSources = []
        showcase.completedUseCases = 0
        showcase.cycleComplete = false
        showcase.currentUseCase = 0
        showcase.currentClip = 0
        showcase.playing = playing === undefined ? true : playing
    }

    function pinShowcase(showcase, useCase, clip, playing) {
        verify(showcase !== null)
        if (showcase === null)
            return
        showcase.failedSources = []
        showcase.completedUseCases = 0
        showcase.cycleComplete = false
        showcase.currentUseCase = useCase
        showcase.currentClip = clip
        showcase.playing = playing
    }

    function test_home_lane_sources_load() {
        for (let index = 0; index < root.laneSources.length; ++index) {
            const source = root.laneSources[index]
            const component = Qt.createComponent("../../qml/" + source)
            compare(component.status, Component.Ready, source + ": " + String(component.errorString()))
            if (component.status !== Component.Ready)
                continue
            const item = createTemporaryObject(component, root)
            verify(item !== null, source + ": object creation failed")
        }
    }

    // The banned vocabulary is assembled from fragments on purpose: the hygiene
    // gate scans tests/ for the same names, so spelling them here would make
    // this very test a violation.
    readonly property var motionStems: ["Anima" + "tion", "Anima" + "tor"]
    readonly property var motionWords: ["Behavi" + "or", "Transi" + "tion",
                                        "Property" + "Action", "Script" + "Action"]

    function motionPattern() {
        const parts = []
        for (const stem of root.motionStems)
            parts.push("\\b[A-Z][A-Za-z0-9_]*" + stem + "\\b")
        for (const word of root.motionWords)
            parts.push("\\b" + word + "\\b")
        return new RegExp(parts.join("|"))
    }

    function test_home_lane_sources_have_no_motion_elements() {
        const motion = root.motionPattern()
        for (let index = 0; index < root.laneSources.length; ++index) {
            const path = "../../qml/" + root.laneSources[index]
            const doc = root.readDocument(Qt.resolvedUrl(path))
            compare(doc.status, 2, path + ": source is unreadable")
            if (doc.status !== 2)
                continue
            const text = root.withoutComments(doc.text)
            const match = motion.exec(text)
            verify(match === null, path + ": motion element '" + (match === null ? "" : match[0])
                   + "' is banned project-wide")
        }
    }

    function test_home_page_structure_and_identity() {
        App.windowWidth = 1280
        const page = root.createLane(root.homePageSource, root, { width: 1082, height: 800 })
        verify(page !== null)
        if (page === null)
            return
        waitForRendering(page)

        compare(page.objectName, "homePage", "route identity")
        compare(page.Accessible.role, Accessible.Grouping)
        compare(page.Accessible.name, "Home")
        verify(page.Accessible.description.length > 0, "page description")

        const tryNow = page.tryNowButton
        const apiGuide = page.apiGuideButton
        verify(tryNow !== null && apiGuide !== null, "primary CTAs missing")
        compare(tryNow.objectName, "tryNowButton")
        compare(apiGuide.objectName, "apiGuideButton")
        compare(tryNow.text, "Try Now →")
        compare(tryNow.Accessible.name, "Try Lucy now")
        verify(tryNow.Accessible.description.length > 0)
        compare(apiGuide.text, "API quickstart guide")
        compare(apiGuide.Accessible.name, "Open API quickstart guide")
        verify(apiGuide.Accessible.description.length > 0)
        verify(tryNow.height >= Metrics.buttonHeight, "primary CTA height")
        verify(tryNow.focusPolicy !== Qt.NoFocus, "primary CTA keyboard reachability")
        verify(apiGuide.focusPolicy !== Qt.NoFocus, "secondary CTA keyboard reachability")

        page.focusPage()
        verify(page.flickable !== null, "page scroller missing")
        compare(page.flickable.clip, true, "page scroller must clip")

        compare(page.modelCardRepeater.count, 3, "three model cards")
        const expectedIds = ["lucy", "virtual-try-on", "restyle"]
        for (let index = 0; index < expectedIds.length; ++index) {
            const card = page.modelCardRepeater.itemAt(index)
            verify(card !== null, "model card " + index + " missing")
            if (card === null)
                continue
            compare(card.objectName, expectedIds[index] + "ModelCard")
            verify(card.title.length > 0 && card.description.length > 0,
                   "card " + index + " copy")
            verify(card.Accessible.name.length > 0, "card " + index + " accessible name")
            verify(card.Accessible.description.length > 0, "card " + index + " accessible description")
            verify(card.focusPolicy !== Qt.NoFocus, "card " + index + " keyboard reachability")
            verify(card.width > 0 && card.height > 0, "card " + index + " geometry")
        }

        const footer = page.footer
        verify(footer !== null, "home footer missing")
        for (const name of ["footerDocumentationButton", "footerContactButton", "footerAccessKeysButton"]) {
            const button = root.findByObjectName(footer, name)
            verify(button !== null, name + " missing")
            if (button !== null) {
                verify(button.Accessible.name.length > 0, name + " accessible name")
                verify(button.height >= Metrics.desktopTargetMin, name + " target size")
            }
        }
    }

    function test_home_cta_and_navigation_behavior() {
        App.windowWidth = 1280
        const page = root.createLane(root.homePageSource, root, { width: 1082, height: 800 })
        verify(page !== null)
        if (page === null)
            return
        waitForRendering(page)

        App.navigatedRoutes = []
        root.click(page.tryNowButton)
        verify(App.navigatedRoutes.indexOf("/models/lucy") >= 0, "Try Now opens the Lucy workspace")

        App.navigatedRoutes = []
        root.click(page.apiGuideButton)
        verify(App.navigatedRoutes.indexOf("/models/lucy?tab=api") >= 0,
               "API quickstart opens the local Lucy API guide")

        App.openedDialogs = []
        page.footer.contactRequested()
        verify(App.openedDialogs.indexOf("contact") >= 0, "footer contact opens the contact dialog")

        App.navigatedRoutes = []
        page.footer.accessKeysRequested()
        verify(App.navigatedRoutes.indexOf("/api-keys") >= 0, "footer API keys opens access keys")

        App.navigatedRoutes = []
        const card = page.modelCardRepeater.itemAt(1)
        verify(card !== null)
        root.click(card)
        verify(App.navigatedRoutes.indexOf("/models/lucy-vton") >= 0,
               "model card opens its own workspace")
    }

    function test_home_cta_keyboard_activation() {
        App.windowWidth = 1280
        const page = root.createLane(root.homePageSource, root, { width: 1082, height: 800 })
        verify(page !== null)
        if (page === null)
            return
        waitForRendering(page)

        App.navigatedRoutes = []
        root.pressKeyOn(page.tryNowButton, Qt.Key_Return)
        verify(App.navigatedRoutes.indexOf("/models/lucy") >= 0,
               "Return activates the primary CTA from the keyboard")

        App.navigatedRoutes = []
        const card = page.modelCardRepeater.itemAt(2)
        verify(card !== null)
        root.pressKeyOn(card, Qt.Key_Space)
        verify(App.navigatedRoutes.indexOf("/models/lucy-restyle") >= 0,
               "Space activates a model card from the keyboard")
    }

    function test_model_card_structure_badges_and_states() {
        const card = root.createLane(root.modelCardSource, root, {
            width: Metrics.contentWidthNarrow,
            title: "Lucy",
            description: "Live video editing",
            videoSource: "qrc:/homepage/models/lucy-edit.webm",
            posterSource: "qrc:/homepage/models/lucy-edit.webp",
            iconSource: "qrc:/icons/models/v2/lucy-edit-live.svg",
            hoverIconSource: "qrc:/icons/models/v2/lucy-edit-live-hover.svg",
            route: "/models/lucy",
            badges: ["Realtime", "Batch"]
        })
        verify(card !== null)
        if (card === null)
            return
        waitForRendering(card)

        compare(card.Accessible.role, Accessible.Button)
        compare(card.Accessible.name, "Lucy. Live video editing")
        compare(card.Accessible.description, "Open the Lucy workspace")

        const badges = root.itemsOfType(card, "Badge_QMLTYPE")
        compare(badges.length, 2, "one badge per registry surface")
        if (badges.length === 2) {
            compare(badges[0].text, "Realtime")
            compare(badges[1].text, "Batch")
            compare(badges[0].variant, "outline", "badges use the hairline outline variant")
        }

        const labels = root.textsOf(card)
        verify(labels.indexOf("Open workspace →") >= 0,
               "model card exposes its CTA affordance: " + labels.join("|"))

        compare(card.previewActive, false, "an idle card shows the poster only")
        compare(card.reducedMotion, false)
        card.reducedMotion = true
        card.forceActiveFocus(Qt.TabFocusReason)
        compare(card.previewActive, false, "reduced motion suppresses the hover preview")
        card.reducedMotion = false
        card.forceActiveFocus(Qt.OtherFocusReason)
        tryVerify(function() { return card.previewActive })
        card.reducedMotion = true
        compare(card.previewActive, false, "reduced motion re-asserts after focus")

        // A failed poster must still leave a framed placeholder behind.
        card.posterSource = "qrc:/homepage/models/missing.webp"
        const rectangles = root.itemsOfType(card, "QQuickRectangle")
        let framed = false
        for (let index = 0; index < rectangles.length; ++index) {
            const frame = rectangles[index]
            if (Math.abs(frame.color.r - Colors.mutedSurface.r) < 0.01
                    && Math.abs(frame.color.g - Colors.mutedSurface.g) < 0.01
                    && Math.abs(frame.color.b - Colors.mutedSurface.b) < 0.01
                    && frame.border.width === Metrics.borderWidth) {
                framed = true
                break
            }
        }
        verify(framed, "media keeps the hairline fallback frame when the poster fails")
    }

    function test_hero_showcase_use_case_and_clip_states() {
        const showcase = root.createLane(root.showcaseSource, root, { width: 590, height: 600 })
        verify(showcase !== null)
        if (showcase === null)
            return
        root.resetShowcase(showcase, true)

        compare(showcase.useCases.length, 6, "six documented use cases")
        const expected = [
            { id: "virtual-try-on", clips: 6 },
            { id: "space-edit", clips: 5 },
            { id: "ad-transcreation", clips: 6 },
            { id: "social-engagement", clips: 6 },
            { id: "product-replacement", clips: 5 },
            { id: "live-shopping", clips: 6 }
        ]
        for (let index = 0; index < expected.length; ++index) {
            compare(showcase.useCases[index].id, expected[index].id, "use case " + index + " identity")
            compare(showcase.useCases[index].clips.length, expected[index].clips,
                    "use case " + index + " clip count")
            verify(showcase.useCases[index].label.length > 0, "use case " + index + " label")
        }
        compare(showcase.variationCount, 5, "base clip plus five variations")
        compare(String(showcase.currentSource).indexOf("qrc:/homepage/hero/virtual-try-on/base.webm"), 0,
                "the first use case starts on its base clip")
        compare(String(showcase.currentPoster).indexOf("qrc:/homepage/hero/virtual-try-on/base.webp"), 0,
                "the poster is the clip first frame")

        showcase.selectUseCase(1)
        compare(showcase.currentUseCase, 1)
        compare(showcase.currentClip, 0, "a use case switch returns to the base clip")
        compare(String(showcase.currentSource).indexOf("qrc:/homepage/hero/space-edit/base.webm"), 0)
        compare(showcase.variationCount, 4, "space edit has four variations")

        showcase.selectVariation(2)
        compare(showcase.currentClip, 2, "a thumbnail selects its variation")
        compare(showcase.clipFor(showcase.activeUseCase, 2).thumb.length > 0, true,
                "variations carry thumbnails")
        compare(showcase.clipFor(showcase.activeUseCase, 0).thumb, "", "the base clip has no thumbnail")
        showcase.selectVariation(2)
        compare(showcase.currentClip, 0, "re-selecting the active variation returns to the base clip")

        showcase.advance()
        compare(showcase.currentClip, 1, "playback advances to the next clip")
        for (let index = 1; index < showcase.activeUseCase.clips.length - 1; ++index)
            showcase.advance()
        compare(showcase.currentUseCase, 1, "the last clip of a use case advances the use case")

        showcase.selectUseCase(5)
        showcase.advanceUseCase()
        compare(showcase.currentUseCase, 0, "the last use case wraps to the first")
        compare(showcase.cycleComplete, false)
        compare(showcase.playing, true)

        showcase.completedUseCases = 5
        showcase.advanceUseCase()
        compare(showcase.cycleComplete, true, "one full pass of every use case completes the cycle")
        compare(showcase.playing, false, "a completed cycle stops on its own")

        showcase.togglePlayback()
        compare(showcase.cycleComplete, false, "play after a completed cycle restarts it")
        compare(showcase.playing, true)
        compare(showcase.completedUseCases, 0)

        showcase.togglePlayback()
        compare(showcase.playing, false, "pause stops playback")
    }

    function test_hero_showcase_reduced_motion() {
        const autoplaying = root.createLane(root.showcaseSource, root, {
            width: 590,
            height: 600,
            reducedMotion: true
        })
        verify(autoplaying !== null)
        if (autoplaying === null)
            return
        compare(autoplaying.playing, false, "reduced motion never autoplays the cycle")

        const showcase = root.createLane(root.showcaseSource, root, { width: 590, height: 600 })
        verify(showcase !== null)
        if (showcase === null)
            return
        root.resetShowcase(showcase, true)
        compare(showcase.playing, true)
        showcase.reducedMotion = true
        compare(showcase.playing, false, "a reduced-motion preference interrupts playback")
    }

    function test_hero_showcase_media_failure_fallback() {
        const showcase = root.createLane(root.showcaseSource, root, { width: 590, height: 600 })
        verify(showcase !== null)
        if (showcase === null)
            return
        root.resetShowcase(showcase, true)

        compare(showcase.mediaUnavailable, false)
        compare(showcase.failedSources.length, 0)

        // A variation failure falls back to the base clip of the same use case.
        showcase.selectUseCase(1)
        showcase.selectVariation(2)
        compare(showcase.currentClip, 2)
        showcase.handleMediaError()
        compare(showcase.currentClip, 0, "a failed variation falls back to the base clip")
        compare(showcase.failedSources.length, 1, "the failed source is remembered")
        compare(showcase.sourceFailed(String(showcase.clipFor(showcase.activeUseCase, 2).source)), true,
                "the failed variation is skipped from now on")

        // Thumbnails of failed variations are hidden instead of dead-clicking.
        const failedVariation = String(showcase.clipFor(showcase.activeUseCase, 1).source)
        showcase.failedSources = [failedVariation]
        const thumbnails = root.itemsOfType(showcase, "VariationThumbnail_QMLTYPE")
        verify(thumbnails.length > 0, "variation thumbnails missing")
        let hiddenThumb = false
        for (let index = 0; index < thumbnails.length; ++index) {
            if (!thumbnails[index].visible)
                hiddenThumb = true
        }
        verify(hiddenThumb, "thumbnails of failed sources are hidden")

        // When every source fails the cycle stops and the poster stays up with
        // an explicit unavailable notice instead of a silent black frame.
        showcase.failedSources = []
        showcase.completedUseCases = 0
        showcase.cycleComplete = false
        showcase.playing = true
        for (let index = 0; index < showcase.useCases.length; ++index) {
            showcase.currentUseCase = index
            showcase.currentClip = 0
            showcase.handleMediaError()
        }
        compare(showcase.failedSources.length, 6, "every use case source is recorded as failed")
        compare(showcase.cycleComplete, true, "a fully failed cycle stops cycling")
        compare(showcase.playing, false)
        compare(showcase.mediaUnavailable, true, "the unavailable state is exposed to the UI")

        const pill = root.findByObjectName(showcase, "heroMediaErrorPill")
        verify(pill !== null, "hero media error pill missing")
        compare(pill.visible, true, "the pill is visible when media is unavailable")
        verify(root.textsOf(pill).indexOf("Preview unavailable") >= 0, "the pill names the failure")
    }

    function test_hero_transport_accessible_names() {
        const showcase = root.createLane(root.showcaseSource, root, { width: 590, height: 600 })
        verify(showcase !== null)
        if (showcase === null)
            return
        root.resetShowcase(showcase, true)
        waitForRendering(showcase)

        compare(showcase.Accessible.role, Accessible.Grouping)
        compare(showcase.Accessible.name, "Live video use cases")

        const playButton = root.findByObjectName(showcase, "showcasePlaybackButton")
        verify(playButton !== null, "playback control missing")
        compare(playButton.Accessible.name, "Pause showcase")
        verify(playButton.Accessible.description.indexOf("Toggle showcase playback") >= 0,
               "playback description")
        compare(playButton.Accessible.role, Accessible.Button)
        verify(playButton.height >= Metrics.desktopTargetMin, "playback target size")
        verify(playButton.width >= Metrics.desktopTargetMin, "playback target size")

        showcase.cycleComplete = true
        verify(playButton.Accessible.description.indexOf("Restart the complete use-case cycle") >= 0,
               "a completed cycle describes the restart action")
        showcase.cycleComplete = false
        showcase.playing = false
        compare(playButton.Accessible.name, "Play showcase", "the paused state announces play")

        const tabList = root.findByAccessibleName(showcase, "Use cases")
        verify(tabList !== null, "use case tab list missing")
        compare(tabList.Accessible.role, Accessible.PageTabList)

        const tabs = root.useCaseTabs(showcase)
        compare(tabs.length, 6, "every use case is a named tab")
        for (let index = 0; index < tabs.length; ++index) {
            compare(tabs[index].Accessible.name, showcase.useCases[index].label,
                    "tab " + index + " accessible name")
            compare(tabs[index].Accessible.description, "Use case " + (index + 1) + " of 6",
                    "tab " + index + " accessible description")
            compare(tabs[index].Accessible.selected, showcase.currentUseCase === index,
                    "tab " + index + " selection state")
            verify(tabs[index].height >= Metrics.controlHeightSm, "tab " + index + " target height")
        }

        const thumbnails = root.itemsOfType(showcase, "VariationThumbnail_QMLTYPE")
        compare(thumbnails.length, showcase.variationCount, "one thumbnail per variation")
        for (let index = 0; index < thumbnails.length; ++index) {
            compare(thumbnails[index].variationNumber, index + 1)
            verify(String(thumbnails[index].thumbnailSource).length > 0,
                   "thumbnail " + index + " source")
        }
        const clearButton = root.findByAccessibleName(showcase, "Clear variation")
        verify(clearButton !== null, "clear affordance exists")
        compare(clearButton.visible, false, "the clear affordance hides for unselected thumbnails")

        root.pinShowcase(showcase, 0, 0, false)
        const frame = root.findByAccessibleName(showcase, "Virtual try-on, paused, base clip")
        verify(frame !== null, "the media frame announces its use case and clip state")

        root.pinShowcase(showcase, 1, 0, true)
        showcase.selectVariation(2)
        const variationFrame = root.findByAccessibleName(showcase, "Space edit, playing, variation 2 of 4")
        verify(variationFrame !== null, "the media frame announces the selected variation")

        root.pinShowcase(showcase, 1, 0, true)
        showcase.failedSources = [String(showcase.clipFor(showcase.activeUseCase, 0).source)]
        const failedFrame = root.findByAccessibleName(showcase, "Space edit, playing, preview unavailable")
        verify(failedFrame !== null, "the media frame announces an unavailable preview")
    }

    function test_hero_transport_keyboard_reachable() {
        const showcase = root.createLane(root.showcaseSource, root, { width: 590, height: 600 })
        verify(showcase !== null)
        if (showcase === null)
            return
        root.resetShowcase(showcase, false)
        waitForRendering(showcase)

        const tabs = root.useCaseTabs(showcase)
        compare(tabs.length, 6)
        compare(tabs[0].focusPolicy, Qt.StrongFocus, "use case tabs are keyboard reachable")

        root.pressKeyOn(tabs[0], Qt.Key_Right)
        compare(showcase.currentUseCase, 1, "the right arrow selects the next use case")
        const focused = root.useCaseTabs(showcase)
        tryVerify(function() { return focused[1].activeFocus })
        root.pressKeyOn(focused[1], Qt.Key_Left)
        compare(showcase.currentUseCase, 0, "the left arrow selects the previous use case")
        root.pressKeyOn(root.useCaseTabs(showcase)[0], Qt.Key_End)
        compare(showcase.currentUseCase, 5, "end jumps to the last use case")
        root.pressKeyOn(root.useCaseTabs(showcase)[5], Qt.Key_Home)
        compare(showcase.currentUseCase, 0, "home jumps to the first use case")

        const playButton = root.findByObjectName(showcase, "showcasePlaybackButton")
        verify(playButton !== null)
        compare(playButton.focusPolicy, Qt.StrongFocus)
        showcase.playing = true
        root.pressKeyOn(playButton, Qt.Key_Space)
        compare(showcase.playing, false, "space pauses a playing cycle")
        root.pressKeyOn(playButton, Qt.Key_Return)
        compare(showcase.playing, true, "return resumes the cycle")

        root.resetShowcase(showcase, false)
        const thumbnails = root.itemsOfType(showcase, "VariationThumbnail_QMLTYPE")
        const firstThumb = root.findByAccessibleName(thumbnails[0], "Variation 1")
        verify(firstThumb !== null, "first variation thumbnail missing")
        compare(firstThumb.focusPolicy, Qt.StrongFocus, "thumbnails are keyboard reachable")
        root.pressKeyOn(firstThumb, Qt.Key_Space)
        compare(showcase.currentClip, 1, "space activates a focused thumbnail")
    }

    function test_hero_media_tokens_match_the_design_system() {
        const showcase = root.createLane(root.showcaseSource, root, { width: 590, height: 600 })
        verify(showcase !== null)
        if (showcase === null)
            return
        root.resetShowcase(showcase, true)
        waitForRendering(showcase)
        root.pinShowcase(showcase, 0, 0, true)

        const rectangles = root.itemsOfType(showcase, "QQuickRectangle")
        let blackMediaFrame = false
        let darkTray = false
        let accentSelectedTab = false
        for (let index = 0; index < rectangles.length; ++index) {
            const rectangle = rectangles[index]
            if (rectangle.color === Colors.background && rectangle.border.color === Colors.border
                    && rectangle.radius === Metrics.radiusLg)
                blackMediaFrame = true
            if (rectangle.color === Colors.scrim && rectangle.border.color === Colors.border)
                darkTray = true
            if (rectangle.color === Colors.primary && rectangle.radius === Metrics.radiusFull)
                accentSelectedTab = true
        }
        verify(blackMediaFrame, "the media frame is the pure black canvas with a hairline border")
        verify(darkTray, "the variation tray is a scrim surface with a hairline border")
        verify(accentSelectedTab, "the selected use case uses the single white accent")

        const tabs = root.useCaseTabs(showcase)
        verify(tabs.length > 0)
        compare(tabs[0].background.color, Colors.primary, "the selected tab is the inverted accent pill")
        compare(tabs[0].contentItem.color, Colors.primaryForeground,
                "selected tab text is the on-accent color")
    }

    function test_variation_thumbnail_states() {
        const thumbnail = root.createLane(root.thumbnailSource, root, {
            thumbnailSource: "qrc:/homepage/hero/virtual-try-on/thumb-01.webp",
            variationNumber: 1,
            selected: false
        })
        verify(thumbnail !== null)
        if (thumbnail === null)
            return
        waitForRendering(thumbnail)

        compare(thumbnail.variationNumber, 1)
        verify(thumbnail.width >= Metrics.minimumTouchTarget, "thumbnail touch target")
        verify(thumbnail.height >= Metrics.minimumTouchTarget, "thumbnail touch target")
        const chip = root.findByAccessibleName(thumbnail, "Variation 1")
        verify(chip !== null, "thumbnail is a control")
        compare(chip.Accessible.description, "Show this variation")
        compare(chip.focusPolicy, Qt.StrongFocus)
        const clear = root.findByAccessibleName(thumbnail, "Clear variation")
        verify(clear !== null, "clear affordance exists")
        compare(clear.visible, false, "the clear affordance hides for unselected thumbnails")

        const selectionSpy = createTemporaryObject(spyComp, root, {
            target: thumbnail,
            signalName: "selectionRequested"
        })
        const clearedSpy = createTemporaryObject(spyComp, root, {
            target: thumbnail,
            signalName: "clearRequested"
        })
        root.click(chip)
        compare(selectionSpy.count, 1, "clicking a thumbnail requests its variation")

        thumbnail.selected = true
        compare(chip.Accessible.description, "Selected variation")
        compare(clear.visible, true, "the clear affordance shows for the selected thumbnail")
        root.click(clear)
        compare(clearedSpy.count, 1, "clear returns to the base clip")
    }

    function test_home_footer_responsive_and_signals() {
        App.windowWidth = 1280
        const footer = root.createLane(root.footerSource, root, { width: 1082, height: 120 })
        verify(footer !== null)
        if (footer === null)
            return
        waitForRendering(footer)

        compare(footer.Accessible.name, "Footer")
        compare(footer.compact, false)
        const rectangles = root.itemsOfType(footer, "QQuickRectangle")
        let hasHairline = false
        for (let index = 0; index < rectangles.length; ++index) {
            if (rectangles[index].height === Metrics.dividerHeight
                    && rectangles[index].color === Colors.borderSubtle)
                hasHairline = true
        }
        verify(hasHairline, "the footer carries the reference hairline separator")

        const documentationSpy = createTemporaryObject(spyComp, root, {
            target: footer,
            signalName: "documentationRequested"
        })
        const contactSpy = createTemporaryObject(spyComp, root, {
            target: footer,
            signalName: "contactRequested"
        })
        const keysSpy = createTemporaryObject(spyComp, root, {
            target: footer,
            signalName: "accessKeysRequested"
        })
        const compactButtons = ["footerDocumentationButton", "footerContactButton", "footerAccessKeysButton"]
        for (let index = 0; index < compactButtons.length; ++index) {
            const button = root.findByObjectName(footer, compactButtons[index])
            verify(button !== null, compactButtons[index] + " missing")
            compare(button.focusPolicy, Qt.StrongFocus, compactButtons[index] + " keyboard reachability")
        }
        root.click(root.findByObjectName(footer, "footerDocumentationButton"))
        root.click(root.findByObjectName(footer, "footerContactButton"))
        root.click(root.findByObjectName(footer, "footerAccessKeysButton"))
        compare(documentationSpy.count, 1)
        compare(contactSpy.count, 1)
        compare(keysSpy.count, 1)

        footer.width = 390
        waitForRendering(footer)
        compare(footer.compact, true, "the footer stacks below the small breakpoint")
        for (let index = 0; index < compactButtons.length; ++index) {
            const button = root.findByObjectName(footer, compactButtons[index])
            verify(button !== null)
            verify(button.height >= Metrics.minimumTouchTarget,
                   compactButtons[index] + " compact touch target")
        }
    }

    function test_home_page_reduced_motion_propagation() {
        const page = root.createLane(root.homePageSource, root, { width: 1082, height: 800 })
        verify(page !== null)
        if (page === null)
            return
        compare(page.reducedMotion,
                Application.styleHints.accessibility.motionPreference === Qt.ReducedMotion,
                "the page follows the OS motion preference")
        compare(page.showcase.reducedMotion, page.reducedMotion, "the hero follows the page preference")
        for (let index = 0; index < page.modelCardRepeater.count; ++index) {
            compare(page.modelCardRepeater.itemAt(index).reducedMotion, page.reducedMotion,
                    "card " + index + " follows the page preference")
        }

        page.reducedMotion = true
        compare(page.showcase.playing, false, "reduced motion stops the hero cycle")
        for (let index = 0; index < page.modelCardRepeater.count; ++index) {
            const card = page.modelCardRepeater.itemAt(index)
            compare(card.previewActive, false, "card " + index + " never autoplays under reduced motion")
        }
    }

    function test_home_page_mobile_layout() {
        App.windowWidth = 390
        const page = root.createLane(root.homePageSource, root, { width: 390, height: 844 })
        verify(page !== null)
        if (page === null)
            return
        waitForRendering(page)

        compare(page.windowNarrow, true, "mobile width is the narrow layout")
        compare(page.windowSideBySide, false, "mobile stacks the hero")
        compare(page.windowCompact, true)
        compare(page.modelColumns, 1, "one model card per row on mobile")
        verify(page.tryNowButton.height >= Metrics.minimumTouchTarget, "mobile CTA touch target")
        verify(page.apiGuideButton.height >= Metrics.minimumTouchTarget, "mobile CTA touch target")
        verify(page.footer.compact, "the footer stacks on mobile")
        for (let index = 0; index < page.modelCardRepeater.count; ++index) {
            const card = page.modelCardRepeater.itemAt(index)
            verify(card.width <= page.flickable.width + 1, "card " + index + " fits the mobile viewport")
            verify(card.height > 0, "card " + index + " geometry")
        }
    }
}
