import XCTest
@testable import StatusTrioCore

@MainActor
final class SettingsNavigationModelTests: XCTestCase {
    func testInitialSelectionIsTheAppIconPageInsideItsOpenFolder() {
        let model = SettingsNavigationModel()
        XCTAssertEqual(model.selectedSection, .appGroups)
        XCTAssertEqual(model.selectedItem, .page(.appGroups))
        XCTAssertEqual(
            model.expandedGroups,
            [.iconAndMenuBar, .systemAndDevices],
            "every visible scrolling folder starts open"
        )
    }

    func testHomeRequestReplacesEditorEvenWhenAlreadyInAggregation() {
        let navigation = SettingsNavigationModel()
        let reveal = SettingsSearchReveal()
        let initial = SettingsView.aggregationIdentity(for: reveal.current)
        reveal.post("appGroups.icon.\(UUID().uuidString)")
        XCTAssertNil(SettingsView.aggregationIdentity(for: reveal.current))
        reveal.clear()
        navigation.apply(section: .appGroups)
        let home = SettingsView.aggregationIdentity(for: reveal.current)
        XCTAssertNotNil(home)
        XCTAssertNotEqual(initial, home)
        reveal.clear()
        navigation.apply(section: .appGroups)
        XCTAssertNotEqual(home, SettingsView.aggregationIdentity(for: reveal.current))
        XCTAssertEqual(navigation.selectedSection, .appGroups)
    }

    // MARK: - Folder model

    func testEveryPageBelongsToExactlyOneFolder() {
        let visibleGroups = SettingsSidebarGroup.scrollingGroups + [SettingsSidebarGroup.pinnedGroup]
        let listed = visibleGroups.flatMap(\.items)
        let expectedVisible: Set<SettingsView.Section> = [
            .appGroups, .dock,
            .battery, .network, .bluetooth, .audio, .brightness, .keepAwake,
            .popover, .general, .about,
        ]
        XCTAssertEqual(
            Set(listed.map(\.section)),
            expectedVisible,
            "every visible settings page must be reachable from the sidebar exactly once"
        )
        XCTAssertEqual(listed.count, expectedVisible.count)
        for item in listed {
            XCTAssertEqual(
                item.group,
                SettingsSidebarGroup.group(for: item.section),
                "\(item.id) must sit in its owning folder"
            )
        }
        XCTAssertEqual(
            SettingsSidebarGroup.iconAndMenuBar.items.map(\.section),
            [.appGroups, .dock]
        )
    }

    func testFolderOrderMatchesTheAgreedSidebar() {
        XCTAssertEqual(
            SettingsSidebarGroup.scrollingGroups,
            [.iconAndMenuBar, .systemAndDevices]
        )
        XCTAssertEqual(
            SettingsSidebarGroup.iconAndMenuBar.items.map(\.id),
            ["page.appGroups", "page.dock"]
        )
        XCTAssertEqual(
            SettingsSidebarGroup.systemAndDevices.items.map(\.section),
            [.battery, .network, .bluetooth, .audio, .brightness, .keepAwake]
        )
        XCTAssertEqual(SettingsSidebarGroup.panelAndApp.items.map(\.section), [.popover, .general, .about])
    }

    // MARK: - Folder expansion

    func testFoldersExpandAndCollapseIndependently() {
        let model = SettingsNavigationModel(expandedGroups: [])

        model.toggle(.iconAndMenuBar)
        model.toggle(.systemAndDevices)
        XCTAssertEqual(model.expandedGroups, [.iconAndMenuBar, .systemAndDevices])

        model.toggle(.systemAndDevices)
        XCTAssertFalse(model.isExpanded(.systemAndDevices))
        XCTAssertTrue(model.isExpanded(.iconAndMenuBar), "other folders stay open")

        model.toggle(.systemAndDevices)
        XCTAssertTrue(model.isExpanded(.systemAndDevices), "each folder toggles on its own")
    }

    func testCollapsingAFolderKeepsTheCurrentPage() {
        let model = SettingsNavigationModel()
        model.select(.battery)
        XCTAssertTrue(model.isExpanded(.systemAndDevices))

        model.toggle(.systemAndDevices)
        XCTAssertEqual(model.selectedSection, .battery)
        XCTAssertFalse(model.isExpanded(.systemAndDevices))
        XCTAssertEqual(model.selectedItem, .page(.battery))
    }

    func testPinnedGroupHoldsThePanelAndAppPages() {
        XCTAssertEqual(
            SettingsSidebarGroup.scrollingGroups + [SettingsSidebarGroup.pinnedGroup],
            [.iconAndMenuBar, .systemAndDevices, .panelAndApp]
        )
        XCTAssertEqual(SettingsSidebarGroup.pinnedGroup, .panelAndApp)
        XCTAssertEqual(
            SettingsSidebarGroup.pinnedGroup.items.map(\.section),
            [.popover, .general, .about]
        )
    }

    func testPinnedPagesNeverJoinTheExpandedFolderState() {
        let model = SettingsNavigationModel()

        model.toggle(.panelAndApp)
        model.expand(.panelAndApp)
        XCTAssertFalse(model.isExpanded(.panelAndApp), "the footer list is not a folder")
        XCTAssertFalse(model.expandedGroups.contains(.panelAndApp))

        model.select(.about)
        XCTAssertEqual(model.selectedSection, .about)
        XCTAssertFalse(model.expandedGroups.contains(.panelAndApp))
    }

    // MARK: - Selecting pages

    func testSelectingPageOpensItsFolder() {
        let model = SettingsNavigationModel()
        model.select(.page(.network))
        XCTAssertEqual(model.selectedSection, .network)
        XCTAssertEqual(model.selectedItem, .page(.network))
        XCTAssertTrue(model.isExpanded(.systemAndDevices), "selecting a page opens its folder")
        XCTAssertTrue(model.isSelected(.page(.network)))
        XCTAssertFalse(model.isSelected(.page(.battery)))
    }

    func testSelectingTheAppIconPageOpensTheIconFolder() {
        let model = SettingsNavigationModel()
        model.toggle(.iconAndMenuBar) // collapse it first
        XCTAssertFalse(model.isExpanded(.iconAndMenuBar))

        model.select(.appIcon)
        XCTAssertEqual(model.selectedSection, .appIcon)
        XCTAssertEqual(model.selectedItem, .page(.appIcon))
        XCTAssertTrue(model.isExpanded(.iconAndMenuBar))
    }

    func testEverySectionIsASingleSidebarPage() {
        let model = SettingsNavigationModel()
        for section in SettingsView.Section.allCases {
            model.select(section)
            XCTAssertEqual(model.selectedSection, section)
            XCTAssertEqual(model.selectedItem, .page(section))
        }
    }

    func testApplyOpensTheRequestedPageAndFolder() {
        let model = SettingsNavigationModel(expandedGroups: [])
        model.apply(section: .appIcon)
        XCTAssertEqual(model.selectedSection, .appIcon)
        XCTAssertEqual(model.selectedItem, .page(.appIcon))
        XCTAssertTrue(model.isExpanded(.iconAndMenuBar))
    }

    // MARK: - Menu-bar instance deep links

    func testRingInstanceDeepLinkRoutesToTheAppIconPageAndKeepsTheID() {
        let store = makeRouteStore()
        let ring = MenuBarInstance(
            name: "Ring",
            content: .ring(IconLayerFields(settings: store))
        )
        store.updateMenuBarInstance(ring)

        let route = SettingsWindowController.resolvedRoute(
            section: .menuBarInstances,
            menuBarInstanceID: ring.id,
            instances: store.menuBarInstances.instances
        )
        XCTAssertEqual(route.section, .appIcon)
        XCTAssertEqual(route.menuBarInstanceID, ring.id)
    }

    func testTextInstanceDeepLinkStaysOnTheMenuBarInstancesPage() {
        let store = makeRouteStore()
        let text = MenuBarInstance(name: "Text", content: .lines(MenuBarLineContent()))
        store.updateMenuBarInstance(text)

        let route = SettingsWindowController.resolvedRoute(
            section: .menuBarInstances,
            menuBarInstanceID: text.id,
            instances: store.menuBarInstances.instances
        )
        XCTAssertEqual(route.section, .menuBarInstances)
        XCTAssertEqual(route.menuBarInstanceID, text.id)
    }

    func testOtherSectionsDropAStrayInstanceID() {
        let store = makeRouteStore()
        let ring = MenuBarInstance(
            name: "Ring",
            content: .ring(IconLayerFields(settings: store))
        )
        store.updateMenuBarInstance(ring)

        let route = SettingsWindowController.resolvedRoute(
            section: .battery,
            menuBarInstanceID: ring.id,
            instances: store.menuBarInstances.instances
        )
        XCTAssertEqual(route.section, .battery)
        XCTAssertNil(route.menuBarInstanceID, "an instance id must not leak into another page")
    }

    func testApplyOpensDeepLinkTargetsFolder() {
        let model = SettingsNavigationModel(expandedGroups: [])

        model.apply(section: .menuBarInstances)
        XCTAssertEqual(model.selectedSection, .menuBarInstances)
        XCTAssertTrue(model.isExpanded(.iconAndMenuBar))

        model.apply(section: .battery)
        XCTAssertEqual(model.selectedSection, .battery)
        XCTAssertTrue(model.isExpanded(.systemAndDevices))

        model.apply(section: .about)
        XCTAssertEqual(model.selectedSection, .about)
        XCTAssertEqual(model.selectedItem, .page(.about), "About selects from the fixed footer")
        XCTAssertFalse(model.isExpanded(.panelAndApp), "the footer list does not expand")
    }

    private func makeRouteStore() -> SettingsStore {
        let suite = "StatusTrioCoreTests.SettingsRoute.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defaults.removePersistentDomain(forName: suite)
        return SettingsStore(defaults: defaults)
    }
}
