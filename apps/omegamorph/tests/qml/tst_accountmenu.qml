import QtQuick
import QtTest
import OmegaMorph

TestCase {
    id: root
    name: "AccountMenu"
    visible: true

    function click(item) {
        waitForRendering(item)
        mouseClick(item)
    }

    Component { id: menuComp; AccountMenu {} }
    Component { id: spyComp; SignalSpy {} }

    function popupOf(menuButton) {
        for (let i = 0; i < menuButton.data.length; ++i) {
            const entry = menuButton.data[i]
            if (entry !== null && entry.opened !== undefined && entry.count !== undefined)
                return entry
        }
        return null
    }

    function menuItemsOf(popup) {
        const items = []
        for (let i = 0; i < popup.contentData.length; ++i) {
            const entry = popup.contentData[i]
            if (entry.objectName !== undefined && entry.objectName.length > 0)
                items.push(entry)
        }
        return items
    }

    function test_trigger_geometry_and_defaults() {
        const menu = createTemporaryObject(menuComp, root)
        compare(menu.objectName, "accountMenu")
        compare(menu.implicitWidth, 48)
        compare(menu.implicitHeight, 32)
        compare(menu.focusPolicy, Qt.StrongFocus)
        compare(menu.profileName, "")
        compare(menu.profileEmail, "")
        compare(menu.displayName, "User")
        compare(menu.accountDetail, "Personal")
    }

    function test_profile_value_resolution() {
        const menu = createTemporaryObject(menuComp, root)
        menu.profile = { name: "Bob" }
        compare(menu.profileName, "Bob")
        compare(menu.displayName, "Bob")
        menu.profile = { display_name: "Ada Lovelace", email: "ada@example.com", name: "Ignored" }
        compare(menu.profileName, "Ada Lovelace")
        compare(menu.profileEmail, "ada@example.com")
        compare(menu.displayName, "Ada Lovelace")
        compare(menu.accountDetail, "ada@example.com")
        compare(menu.valueFromProfile(["missing", "email"]), "ada@example.com")
        compare(menu.valueFromProfile(["missing"]), "")
        menu.profile = null
        compare(menu.valueFromProfile(["email"]), "")
    }

    function test_icon_paths() {
        const menu = createTemporaryObject(menuComp, root)
        for (const kind of ["personal", "usage", "apiKeys", "billing", "signOut", "chevron"])
            verify(menu.iconPath(kind).length > 0, "missing icon path for " + kind)
        compare(menu.iconPath("unknown-kind"), "")
    }

    function test_menu_opens_on_click() {
        const menu = createTemporaryObject(menuComp, root)
        const popup = popupOf(menu)
        verify(popup !== null)
        compare(popup.opened, false)
        compare(popup.width, 256)
        click(menu)
        compare(popup.opened, true)
        popup.close()
        compare(popup.opened, false)
    }

    function test_menu_structure() {
        const menu = createTemporaryObject(menuComp, root)
        menu.openMenu(false)
        const popup = popupOf(menu)
        compare(popup.opened, true)
        const items = menuItemsOf(popup)
        const names = items.map(function(item) { return item.objectName })
        for (const expected of ["accountProfile", "personalAccountMenuItem", "accountCredits",
                                "usageMenuItem", "apiKeysMenuItem", "billingMenuItem", "signOutMenuItem"])
            verify(names.indexOf(expected) >= 0, "missing menu item " + expected)
        const credits = items[names.indexOf("accountCredits")]
        compare(credits.contentItem.objectName, "menuCreditBalance")
        menu.credits = 1234
        compare(credits.contentItem.credits, 1234)
        const signOut = items[names.indexOf("signOutMenuItem")]
        compare(signOut.Accessible.name, "Sign out")
        popup.close()
    }

    function test_menu_actions_drive_app_singleton() {
        App.currentRoute = "/"
        App.navigatedRoutes = []
        Auth.logoutCalls = 0
        const menu = createTemporaryObject(menuComp, root)
        menu.openMenu(false)
        const popup = popupOf(menu)
        const items = menuItemsOf(popup)
        const byName = {}
        for (const item of items)
            byName[item.objectName] = item
        byName["usageMenuItem"].triggered()
        compare(popup.opened, false)
        compare(App.currentRoute, "/usage")
        menu.openMenu(false)
        const byName2 = {}
        for (const item of menuItemsOf(popupOf(menu)))
            byName2[item.objectName] = item
        byName2["signOutMenuItem"].triggered()
        compare(Auth.logoutCalls, 1)
        compare(popupOf(menu).opened, false)
        App.currentRoute = "/"
    }

    function test_open_menu_with_last_item_focuses_end() {
        const menu = createTemporaryObject(menuComp, root)
        menu.openMenu(true)
        const popup = popupOf(menu)
        compare(popup.opened, true)
        compare(popup.currentIndex, popup.count - 1)
        menu.openMenu(false)
        compare(popup.currentIndex, popup.count - 1)
        popup.close()
    }
}
