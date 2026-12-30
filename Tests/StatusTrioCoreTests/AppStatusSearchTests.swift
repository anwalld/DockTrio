import XCTest
@testable import StatusTrioCore

@MainActor
final class AppStatusSearchTests: XCTestCase {
    func testTwoColumnCreationSlotsAndLiveMenuOrder() throws {
        XCTAssertEqual((0...6).map { AppGroupsSettings.creationCount(for: $0) }, [2, 1, 2, 1, 2, 1, 2])
        var config = AppStatusConfiguration()
        let id = try XCTUnwrap(config.createIcon())
        let entries = AppGroupsSettings.previewEntries(config: config, rings: [], showsMain: true, dock: false)
        let key = "group:\(id.uuidString)"
        XCTAssertEqual(AppGroupsSettings.ordered(entries, positions: [key: -60, "main": -90]).map(\.id), ["main", key])
        XCTAssertEqual(AppGroupsSettings.ordered(entries, positions: [key: -90, "main": -60]).map(\.id), [key, "main"])
        XCTAssertEqual(AppGroupsSettings.ordered(entries, positions: [:]).map(\.id), entries.map(\.id))
    }

    func testPreviewIncludesDockOnlyTargetsOnceAndExcludesHiddenIcons() throws {
        var config = AppStatusConfiguration()
        let id = try XCTUnwrap(config.createIcon())
        config.createIcon()
        config.icons[1].showsInMenuBar = false
        func entries(main: Bool, dock: Bool) -> [String] {
            AppGroupsSettings.previewEntries(config: config, rings: [], showsMain: main, dock: dock).map(\.id)
        }
        config.dockID = id
        let key = "group:\(id.uuidString)"
        XCTAssertEqual(entries(main: false, dock: true), [key])
        config.icons[0].showsInMenuBar = false
        XCTAssertEqual(entries(main: false, dock: true), [key])
        XCTAssertEqual(entries(main: true, dock: false), ["main"])
        config.dockID = nil
        XCTAssertEqual(entries(main: false, dock: true), ["main"])
        XCTAssertEqual(entries(main: true, dock: true), ["main"])
    }

    func testSearchAcrossLanguages() throws {
        for language in ["en", "zh-Hans"] {
            let suite = "AppStatusSearchTests.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let text = Localization(defaults: defaults, preferredLanguages: [language])
            func results(_ query: String) -> [SettingsSearchIndex.Result] {
                SettingsSearchIndex.search(
                    query, localize: { text.string($0) }, pageTitle: { $0.title(text) }
                )
            }
            for term in ["App Groups", "app status", "应用聚合", "聚合图标"] {
                XCTAssertTrue(results(term).contains(.page(.appGroups)), term)
            }
            for (query, anchor) in [
                ("slot scale", "scale"), ("槽位缩放", "scale"),
                ("system activity", "activity"), ("底弧", "activity"),
                ("app capabilities", "members"), ("共享槽位", "members"),
                ("aggregate icon size", "size"), ("聚合图标大小", "size"),
                ("aggregate dock", "dock"), ("聚合程序坞", "dock")
            ] {
                XCTAssertTrue(results(query).contains {
                    $0.section == .appGroups && $0.entry?.reveal == "appGroups.\(anchor)"
                }, query)
            }
        }
    }

    func testMissingGroupsRouteToCreationWithoutChangingDockSelection() throws {
        let targets = SettingsSearchIndex.entries.filter { $0.section == .appGroups }
        XCTAssertFalse(targets.isEmpty)
        for entry in targets {
            let anchor = try XCTUnwrap(entry.reveal)
            XCTAssertEqual(AppGroupsSettings.revealAnchor(anchor, hasIcons: true), anchor)
            XCTAssertEqual(
                AppGroupsSettings.revealAnchor(anchor, hasIcons: false),
                anchor == "appGroups.dock" ? anchor : "appGroups.new"
            )
        }
    }
}
