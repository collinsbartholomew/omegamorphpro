import QtQuick
import QtMultimedia
import QtTest
import OmegaMorph

TestCase {
    id: root
    name: "ParityMedia"
    visible: true

    Component { id: vsComp; VideoSurface {} }
    Component { id: pipComp; InputPip {} }
    Component { id: scComp; StageControls {} }
    Component { id: basComp; BeforeAfterSlider {} }
    Component { id: surfComp; Item {
        property bool fullscreen: false
        function toggleFullscreen() { fullscreen = !fullscreen }
    } }

    function init() {
        Session.reset()
        Media.reset()
    }

    function cleanup() {
        Session.reset()
        Media.reset()
    }

    function click(item) {
        waitForRendering(item)
        mouseClick(item)
    }

    function signalSpy(target, signalName) {
        const calls = []
        const handler = function() { calls.push(Array.prototype.slice.call(arguments)) }
        target[signalName].connect(handler)
        return { calls: calls, detach: function() { target[signalName].disconnect(handler) } }
    }

    function findByAccessibleName(item, name) {
        if (item.Accessible !== undefined && item.Accessible.name === name)
            return item
        for (let i = 0; i < item.children.length; ++i) {
            const found = findByAccessibleName(item.children[i], name)
            if (found !== null)
                return found
        }
        return null
    }

    function findText(item, text) {
        if (item.text !== undefined && item.text === text)
            return item
        for (let i = 0; i < item.children.length; ++i) {
            const found = findText(item.children[i], text)
            if (found !== null)
                return found
        }
        return null
    }

    function findAllByAccessibleName(item, name, out) {
        if (item.Accessible !== undefined && item.Accessible.name === name)
            out.push(item)
        for (let i = 0; i < item.children.length; ++i)
            findAllByAccessibleName(item.children[i], name, out)
    }

    function visibleButton(item, name) {
        const out = []
        findAllByAccessibleName(item, name, out)
        for (let i = 0; i < out.length; ++i)
            if (out[i].visible)
                return out[i]
        return null
    }

    function inputHeader(pip) {
        for (let i = 0; i < pip.children.length; ++i) {
            const c = pip.children[i]
            if (c.children === undefined)
                continue
            for (let j = 0; j < c.children.length; ++j) {
                if (c.children[j].text === qsTr("Input"))
                    return c
            }
        }
        return null
    }

    function placeholderRect(surface) {
        for (let i = 0; i < surface.children.length; ++i) {
            const child = surface.children[i]
            if (child.color === Colors.card)
                return child
        }
        return null
    }

    // ── VideoSurface: aspect/fit mode, placeholder states, tokens, sink ──
    function test_video_surface_defaults() {
        const surf = createTemporaryObject(vsComp, root)
        compare(surf.fillMode, VideoOutput.PreserveAspectFit)
        compare(surf.color, Colors.background)
        compare(surf.normalizedKind, "stage")
        compare(surf.hasContent, false)
        const ph = placeholderRect(surf)
        verify(ph !== null && ph.visible)
        compare(ph.children[0].text, qsTr("No output yet"))
        compare(surf.Accessible.role, Accessible.StaticText)
        compare(surf.Accessible.name.indexOf(qsTr("Output video")), 0)
        surf.destroy()
    }

    function test_video_surface_placeholder_states() {
        const surf = createTemporaryObject(vsComp, root)
        Session.active = true
        Session.stateName = "connecting"
        Session.statusText = qsTr("Connecting\u2026")
        Session.hasFirstFrame = false
        const ph = placeholderRect(surf)
        verify(ph.visible)
        compare(ph.children[0].text, qsTr("Connecting\u2026"))

        Session.hasFirstFrame = true
        verify(!ph.visible)

        Session.hasFirstFrame = false
        Session.statusText = qsTr("Session failed")
        compare(ph.children[0].text, qsTr("Session failed"))
        compare(surf.Accessible.name.indexOf(qsTr("Session failed")) >= 0, true)
        Session.reset()
        surf.destroy()
    }

    function test_video_surface_input_states() {
        const surf = createTemporaryObject(vsComp, root)
        surf.kind = "input"
        Media.sourceType = "none"
        compare(placeholderRect(surf).children[0].text, qsTr("Select video input"))
        compare(surf.Accessible.name.indexOf(qsTr("Input video")) >= 0, true)

        Media.sourceType = "camera"
        Media.permissionStatus = "denied"
        compare(placeholderRect(surf).children[0].text, qsTr("Camera permission was denied"))

        Media.permissionStatus = "granted"
        Media.cameraActive = false
        compare(placeholderRect(surf).children[0].text, qsTr("Camera is off"))

        Media.sourceType = "example"
        Media.sourceActive = true
        compare(placeholderRect(surf).children[0].text, qsTr("Preparing video"))
        surf.destroy()
    }

    function test_video_surface_tokens() {
        const surf = createTemporaryObject(vsComp, root)
        compare(surf.fillMode, VideoOutput.PreserveAspectFit)
        compare(surf.color, Colors.background)
        const ph = placeholderRect(surf)
        compare(ph.color, Colors.card)
        const txt = ph.children[0]
        compare(txt.color, Colors.mutedForeground)
        compare(txt.font.pixelSize, Theme.fontBody.pixelSize)
        surf.destroy()
    }

    function test_video_surface_sink_binding() {
        const surf = createTemporaryObject(vsComp, root)
        compare(surf.bindSink(), true)
        compare(surf.sinkBound, true)
        compare(surf.boundKind, "stage")
        surf.unbindSink()
        compare(surf.sinkBound, false)
        surf.destroy()
    }

    function test_video_surface_fullscreen() {
        const surf = createTemporaryObject(vsComp, root)
        surf.toggleFullscreen()
        compare(surf.fullscreen, true)
        surf.toggleFullscreen()
        compare(surf.fullscreen, false)
        App.escapeRequested()
        compare(surf.fullscreen, false)
        surf.destroy()
    }

    // ── InputPip: layouts, mirror, switching, focus and accessible names ──
    function test_input_pip_pip_layout() {
        const pip = createTemporaryObject(pipComp, root)
        compare(pip.layoutMode, "pip")
        compare(pip.overlay, true)
        verify(pip !== null)
        verify(pip.width > 0 && pip.height > 0)
        verify(inputHeader(pip) !== null && !inputHeader(pip).visible)

        const btn = visibleButton(pip, qsTr("Change video input"))
        verify(btn !== null)
        verify(btn.visible)
        compare(btn.height, pip.targetHeight)
        compare(btn.Accessible.name, qsTr("Change video input"))

        compare(pip.videoSurface.kind, "pip")
        compare(pip.Accessible.name, qsTr("Input preview: No input"))
        compare(pip.videoSurface.Accessible.name, qsTr("Live input: No input"))
        pip.destroy()
    }

    function test_input_pip_side_by_side() {
        const pip = createTemporaryObject(pipComp, root)
        pip.layoutMode = "side-by-side"
        compare(pip.overlay, false)
        verify(inputHeader(pip) !== null && inputHeader(pip).visible)
        const btn = visibleButton(pip, qsTr("Change video input"))
        verify(btn !== null && btn.visible)
        pip.destroy()
    }

    function test_input_pip_input_label() {
        const pip = createTemporaryObject(pipComp, root)
        compare(pip.inputLabel, qsTr("No input"))
        Media.sourceType = "camera"
        Media.currentDeviceName = "Webcam"
        compare(pip.inputLabel, qsTr("Webcam"))
        compare(pip.Accessible.name, qsTr("Input preview: Webcam"))
        compare(pip.videoSurface.Accessible.name, qsTr("Live input: Webcam"))
        Media.sourceType = "upload"
        compare(pip.inputLabel, qsTr("Uploaded video"))
        Media.sourceType = "example"
        compare(pip.inputLabel, qsTr("Example video"))
        pip.destroy()
    }

    function test_input_pip_change_input() {
        const pip = createTemporaryObject(pipComp, root)
        const sp = signalSpy(pip, "changeInputRequested")
        const btn = visibleButton(pip, qsTr("Change video input"))
        verify(btn !== null)
        click(btn)
        compare(sp.calls.length, 1)
        sp.detach()
        pip.destroy()
    }

    // ── StageControls: stop/fullscreen/quality/download enabled semantics ──
    function test_stage_controls_stop() {
        const sc = createTemporaryObject(scComp, root)
        const stop = findByAccessibleName(sc, qsTr("Stop session"))
        verify(stop !== null)
        compare(stop.enabled, false)
        Session.active = true
        compare(stop.enabled, true)
        const sp = signalSpy(sc, "stopRequested")
        sc.stopSession()
        compare(sp.calls.length, 1)
        compare(Session.stopSessionCalls, 1)
        sp.detach()
        Session.active = false
        compare(stop.enabled, false)
        sc.destroy()
    }

    function test_stage_controls_fullscreen() {
        const sc = createTemporaryObject(scComp, root)
        const btn = findByAccessibleName(sc, qsTr("Expand video"))
        verify(btn !== null)
        compare(btn.text, qsTr("Expand video"))
        compare(btn.Accessible.pressed, false)
        compare(btn.enabled, false)
        const surf = createTemporaryObject(surfComp, root)
        sc.videoSurface = surf
        compare(btn.enabled, true)
        sc.requestFullscreen()
        compare(surf.fullscreen, true)
        compare(btn.text, qsTr("Exit fullscreen"))
        compare(btn.Accessible.pressed, true)
        sc.requestFullscreen()
        compare(surf.fullscreen, false)
        compare(btn.text, qsTr("Expand video"))
        compare(btn.Accessible.pressed, false)
        sc.videoSurface = null
        compare(btn.enabled, false)
        surf.destroy()
        sc.destroy()
    }

    function test_stage_controls_download_recording() {
        const sc = createTemporaryObject(scComp, root)
        Session.active = false
        Media.recording = false
        Media.recordingPath = "/tmp/omegamorph-recording.mp4"
        const btn = findByAccessibleName(sc, qsTr("Download recording"))
        verify(btn !== null)
        compare(btn.enabled, true)
        compare(sc.localFileUrl("/tmp/omegamorph-recording.mp4"), "file:///tmp/omegamorph-recording.mp4")
        sc.downloadRecording()
        Media.recordingPath = ""
        compare(btn.enabled, false)
        sc.destroy()
    }

    function test_stage_controls_quality_indicator() {
        const sc = createTemporaryObject(scComp, root)
        Session.stateName = "connected"
        Session.connectionQuality = "good"
        Session.active = true
        const pill = findByAccessibleName(sc, qsTr("Good connection"))
        verify(pill !== null && pill.visible)
        Session.active = false
        verify(!pill.visible)
        sc.destroy()
    }

    function test_stage_controls_layout_switching() {
        const sc = createTemporaryObject(scComp, root)
        compare(sc.layoutMode, "pip")
        const side = findByAccessibleName(sc, qsTr("Use side-by-side input and output layout"))
        const pipBtn = findByAccessibleName(sc, qsTr("Use picture-in-picture input layout"))
        verify(side !== null && pipBtn !== null)
        verify(side.checkable && pipBtn.checkable)
        compare(side.checked, false)
        compare(pipBtn.checked, true)

        const sp = signalSpy(sc, "layoutRequested")
        sc.selectLayout("side-by-side")
        compare(sc.layoutMode, "side-by-side")
        compare(side.checked, true)
        compare(pipBtn.checked, false)
        compare(sp.calls.length, 1)
        compare(sp.calls[0][0], "side-by-side")

        sc.selectLayout("pip")
        compare(sc.layoutMode, "pip")
        compare(side.checked, false)
        compare(pipBtn.checked, true)
        compare(sp.calls.length, 2)
        compare(sp.calls[1][0], "pip")
        sp.detach()
        sc.destroy()
    }

    // ── BeforeAfterSlider: handle, keyboard, a11y, divider ──
    function test_before_after_defaults() {
        const slider = createTemporaryObject(basComp, root)
        compare(slider.from, 0)
        compare(slider.to, 100)
        compare(slider.value, 50)
        compare(slider.keyboardStep, 5)
        compare(slider.stepSize, slider.keyboardStep)
        compare(slider.hasBefore, false)
        compare(slider.hasAfter, false)
        compare(slider.Accessible.role, Accessible.Slider)
        compare(slider.Accessible.name, qsTr("Compare the sample image with the preview"))
        compare(slider.Accessible.description.indexOf(qsTr("left and right arrow keys")) >= 0, true)
        compare(slider.implicitWidth, 400)
        verify(slider.implicitHeight > 0)
        slider.destroy()
    }

    function test_before_after_keyboard() {
        const slider = createTemporaryObject(basComp, root)
        slider.forceActiveFocus()
        verify(slider.activeFocus)
        const sp = signalSpy(slider, "comparisonChanged")
        keyPress(Qt.Key_Left)
        compare(slider.value, 45)
        compare(sp.calls.length, 1)
        compare(sp.calls[0][0], 45)
        keyPress(Qt.Key_Right)
        compare(slider.value, 50)
        keyPress(Qt.Key_Home)
        compare(slider.value, 0)
        keyPress(Qt.Key_End)
        compare(slider.value, 100)
        keyPress(Qt.Key_Left)
        compare(slider.value, 95)
        sp.detach()
        slider.destroy()
    }

    function test_before_after_ignores_keys_when_disabled() {
        const slider = createTemporaryObject(basComp, root)
        slider.enabled = false
        const sp = signalSpy(slider, "comparisonChanged")
        keyPress(Qt.Key_Right)
        compare(slider.value, 50)
        compare(sp.calls.length, 0)
        sp.detach()
        slider.destroy()
    }

    function test_before_after_divider_position() {
        const slider = createTemporaryObject(basComp, root)
        slider.width = 400
        slider.value = 50
        compare(slider.dividerPosition, 200)
        slider.value = 25
        compare(slider.dividerPosition, 100)
        slider.value = 100
        compare(slider.dividerPosition, 400)
        slider.destroy()
    }

    function test_before_after_missing_images() {
        const slider = createTemporaryObject(basComp, root)
        slider.beforeSource = "qrc:/does-not-exist.png"
        slider.afterSource = "qrc:/also-missing.png"
        tryVerify(function() {
            const m = findText(slider, qsTr("Preview image unavailable"))
            return m !== null && m.visible
        }, 2000)
        compare(slider.hasBefore, true)
        compare(slider.hasAfter, true)
        const missing = findText(slider, qsTr("Preview image unavailable"))
        verify(missing !== null && missing.visible)
        const pills = []
        collectPills(slider, pills)
        // images are in error state: no divider labels may leak through
        for (let i = 0; i < pills.length; ++i)
            verify(!pills[i].visible)
        slider.destroy()
    }

    function collectPills(item, out) {
        for (let i = 0; i < item.children.length; ++i) {
            const child = item.children[i]
            if (child.color === Colors.background && child.height === Metrics.controlHeightXs && child.width > 0)
                out.push(child)
            collectPills(child, out)
        }
    }
}
