import QtQuick
import QtTest
import QtQuick.Controls as Controls
import OmegaMorph

TestCase {
    id: root
    name: "Dialogs"
    visible: true
    width: 800
    height: 600

    function click(item) {
        waitForRendering(item)
        mouseClick(item)
    }

    Component { id: confirmComp; ConfirmDialog {} }
    Component { id: contactComp; ContactDialog {} }
    Component { id: enterpriseComp; EnterpriseDialog {} }
    Component { id: deepfakeComp; DeepfakeDialog {} }
    Component { id: watermarkComp; WatermarkDialog {} }
    Component { id: idleComp; IdleDisconnectDialog {} }
    Component { id: spyComp; SignalSpy {} }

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

    function findButtonByName(item, name) {
        if (item.Accessible !== undefined && item.Accessible.role === Accessible.Button
                && item.Accessible.name === name && typeof item.clicked === "function")
            return item
        for (let i = 0; i < item.children.length; ++i) {
            const found = findButtonByName(item.children[i], name)
            if (found !== null)
                return found
        }
        return null
    }

    function test_confirm_dialog_defaults() {
        const dlg = createTemporaryObject(confirmComp, root)
        compare(dlg.destructive, false)
        compare(dlg.busy, false)
        compare(dlg.autoCloseOnConfirm, true)
        compare(dlg.showCloseButton, true)
        compare(dlg.header, null)
        compare(dlg.modal, true)
        compare(dlg.closePolicy, Controls.Popup.CloseOnEscape)
        compare(dlg.standardButtons, Controls.Dialog.NoButton)
        compare(dlg.confirmText, "Confirm")
        compare(dlg.cancelText, "Cancel")
        verify(dlg.width > 0)
        compare(dlg.width, Math.min(512, dlg.maximumWidth))
        compare(dlg.compactActions, dlg.width < 480)
    }

    function test_custom_dialogs_disable_basic_header() {
        const specs = [
            { source: "../../qml/studio/PresetDeleteDialog.qml", properties: ({}) },
            { source: "../../qml/studio/PresetVersionHistoryDialog.qml", properties: ({}) },
            { source: "../../qml/studio/PreviewComparison.qml", properties: ({ presetId: "user-local-preset" }) },
            { source: "../../qml/accesskeys/ActivationDialog.qml", properties: ({}) }
        ]
        for (const spec of specs) {
            const comp = Qt.createComponent(spec.source)
            compare(comp.status, Component.Ready, String(comp.errorString()))
            const dialog = createTemporaryObject(comp, root, spec.properties)
            verify(dialog !== null, spec.source)
            compare(dialog.header, null, spec.source)
        }
    }

    function test_confirm_dialog_signals() {
        const dlg = createTemporaryObject(confirmComp, root)
        const confirmedSpy = createTemporaryObject(spyComp, root, { target: dlg, signalName: "confirmed" })
        const cancelledSpy = createTemporaryObject(spyComp, root, { target: dlg, signalName: "cancelled" })
        dlg.accept()
        compare(confirmedSpy.count, 1)
        compare(cancelledSpy.count, 0)
        dlg.reject()
        compare(confirmedSpy.count, 1)
        compare(cancelledSpy.count, 1)
    }

    function test_confirm_dialog_open_close_and_buttons() {
        const dlg = createTemporaryObject(confirmComp, root)
        dlg.message = "Delete preset?"
        dlg.open()
        tryVerify(function() { return dlg.opened })
        const cancel = findButtonByName(dlg.contentItem, "Cancel")
        const confirm = findButtonByName(dlg.contentItem, "Confirm")
        verify(cancel !== null && confirm !== null)
        compare(cancel.enabled, true)
        dlg.busy = true
        compare(cancel.enabled, false)
        compare(confirm.enabled, false)
        dlg.busy = false
        const confirmedSpy = createTemporaryObject(spyComp, root, { target: dlg, signalName: "confirmed" })
        click(confirm)
        compare(confirmedSpy.count, 1)
        tryVerify(function() { return !dlg.opened })
    }

    function test_confirm_dialog_action_lifecycle() {
        const dlg = createTemporaryObject(confirmComp, root)
        const confirmedSpy = createTemporaryObject(spyComp, root, { target: dlg, signalName: "confirmed" })
        const cancelledSpy = createTemporaryObject(spyComp, root, { target: dlg, signalName: "cancelled" })
        dlg.enter = null
        dlg.exit = null
        dlg.open()
        tryVerify(function() { return dlg.opened })

        const cancel = findButtonByName(dlg.contentItem, "Cancel")
        const confirm = findButtonByName(dlg.contentItem, "Confirm")
        const close = findButtonByName(dlg.contentItem, "Close")
        verify(cancel !== null && confirm !== null && close !== null)

        dlg.autoCloseOnConfirm = false
        click(confirm)
        compare(confirmedSpy.count, 1)
        compare(cancelledSpy.count, 0)
        compare(dlg.opened, true, "a deferred confirmation must remain open")

        dlg.autoCloseOnConfirm = true
        click(confirm)
        compare(confirmedSpy.count, 2)
        compare(cancelledSpy.count, 0)
        tryVerify(function() { return !dlg.opened })

        dlg.open()
        tryVerify(function() { return dlg.opened })
        click(cancel)
        compare(confirmedSpy.count, 2)
        compare(cancelledSpy.count, 1)
        tryVerify(function() { return !dlg.opened })

        dlg.open()
        tryVerify(function() { return dlg.opened })
        click(close)
        compare(confirmedSpy.count, 2)
        compare(cancelledSpy.count, 2)
        tryVerify(function() { return !dlg.opened })
    }

    function test_contact_dialog_validation() {
        const dlg = createTemporaryObject(contactComp, root)
        compare(dlg.emailError("not-an-email").length > 0, true)
        compare(dlg.emailError("ada@example.com"), "")
        compare(dlg.nameError("A", "First name").length > 0, true)
        compare(dlg.nameError("Ada", "First name"), "")
        compare(dlg.companyError("X").length > 0, true)
        compare(dlg.companyError("Analytical Engines"), "")
        compare(dlg.industryError("Nope").length > 0, true)
        compare(dlg.industryError(dlg.industryOptions[0]), "")
        compare(dlg.companySizeError("huge").length > 0, true)
        compare(dlg.companySizeError(dlg.companySizeOptions[0]), "")
        compare(dlg.productsError(["Nope"]).length > 0, true)
        compare(dlg.productsError([dlg.productOptions[0]]), "")
        compare(dlg.messageError("short").length > 0, true)
        compare(dlg.messageError("a sufficiently long message"), "")
        compare(dlg.validForm(), false)
        dlg.firstName = "Ada"
        dlg.lastName = "Lovelace"
        dlg.email = "ada@example.com"
        dlg.companyName = "Analytical Engines"
        dlg.industry = dlg.industryOptions[0]
        dlg.companySize = dlg.companySizeOptions[0]
        dlg.products = [dlg.productOptions[0]]
        dlg.message = "a sufficiently long message"
        compare(dlg.validForm(), true)
    }

    function test_enterprise_dialog_validation() {
        const dlg = createTemporaryObject(enterpriseComp, root)
        compare(dlg.spendError("Nope").length > 0, true)
        compare(dlg.spendError(dlg.spendOptions[0]), "")
        compare(dlg.volumeError("Nope").length > 0, true)
        compare(dlg.volumeError(dlg.volumeOptions[0]), "")
        compare(dlg.overageError("Nope").length > 0, true)
        compare(dlg.overageError(dlg.overageOptions[0]), "")
        compare(dlg.modelsError(["Nope"]).length > 0, true)
        compare(dlg.modelsError([dlg.modelOptions[0]]), "")
        compare(dlg.useCaseError("short").length > 0, true)
        compare(dlg.useCaseError("a real use case description"), "")
        compare(dlg.emailError("bad"), dlg.emailError("bad"))
        verify(dlg.modelOptions.length >= 5)
    }

    function test_deepfake_dialog_state() {
        Config.setValue("session/deepfakeDisclosureAcknowledged", true)
        const dlg = createTemporaryObject(deepfakeComp, root)
        compare(dlg.dialogId, "deepfake-disclosure")
        compare(dlg.acknowledged, true)
        compare(dlg.modal, true)
        compare(dlg.closePolicy, Controls.Popup.NoAutoClose)
        compare(dlg.opened, false)
        verify(dlg.width <= 512)
        compare(dlg.compact, dlg.dialogAvailableWidth < 640)
        Config.setValue("session/deepfakeDisclosureAcknowledged", false)
    }

    function test_watermark_dialog_state() {
        Config.setValue("session/watermarkDisclosureAcknowledged", true)
        const dlg = createTemporaryObject(watermarkComp, root)
        compare(dlg.dialogId, "watermark-disclosure")
        compare(dlg.grandfathered, false)
        compare(dlg.watermarkActive, false)
        compare(dlg.statusLoading, false)
        verify(dlg.titleText.length > 0)
        verify(dlg.descriptionText.length > 0)
        compare(dlg.boolValue(true), true)
        compare(dlg.boolValue("yes"), false)
        compare(dlg.textValue("abc"), "abc")
        compare(dlg.textValue(null), "")
        dlg.status = { grandfathered: true, active: true, isLoading: false }
        compare(dlg.grandfathered, true)
        compare(dlg.watermarkActive, true)
        Config.setValue("session/watermarkDisclosureAcknowledged", false)
    }

    function test_idle_disconnect_dialog() {
        const dlg = createTemporaryObject(idleComp, root)
        compare(dlg.dialogId, "idle-disconnect")
        compare(dlg.secondsRemaining, 30)
        verify(dlg.countdownText.indexOf("30") >= 0)
        compare(dlg.opened, false)
        Session.confirmActiveCalls = 0
        const spy = createTemporaryObject(spyComp, root, { target: dlg, signalName: "confirmed" })
        dlg.stayActive()
        compare(Session.confirmActiveCalls, 1)
        compare(spy.count, 1)
        Session.idleConfirmationOpen = true
        Session.idleSecondsRemaining = 7
        compare(dlg.secondsRemaining, 7)
        Session.idleConfirmationOpen = false
        Session.idleSecondsRemaining = 30
    }
}
