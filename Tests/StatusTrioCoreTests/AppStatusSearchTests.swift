import XCTest
@testable import StatusTrioCore

@MainActor
final class AppStatusSearchTests: XCTestCase {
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
