import AppKit
import Testing
@testable import StatusTrioCore

@MainActor
struct AppStatusLifecycleTests {
    private func app(_ id: String) -> DiscoveredApp {
        .init(id: id, name: id, url: URL(fileURLWithPath: "/Examples/\(id).app"),
              team: nil, version: "1", stamp: .distantPast, metadataStamp: .distantPast,
              executableStamp: .distantPast, executable: id)
    }

    @Test func onlyConfigurationRemovalClearsAutosave() throws {
        let suite = "AppStatus.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults, systemChargeLimit: { nil })
        let runtime = store.appStatusRuntime
        let bar = MenuBarInstancesControllerTests.FakeBar()
        let menu = AppStatusMenu(store: store, text: Localization(defaults: defaults, preferredLanguages: ["en"]),
                                 provider: bar, settings: {}, dismiss: {})
        var groups = AppStatusConfiguration()
        for id in ["a", "b", "missing"] {
            groups.bind(.init(id: id, team: nil, position: 0), to: nil)
        }
        store.setAppStatusGroups(groups)
        let markers = groups.icons.map { "statusTrio.appStatus.\($0.id.uuidString)" }
        let keys = markers.map { "NSStatusItem Preferred Position " + $0 }
        for key in keys { defaults.set(55, forKey: key) }
        let visibleKey = "NSStatusItem Visible " + markers[0]
        defaults.set(true, forKey: visibleKey)
        menu.start()
        runtime.bind(to: store)
        runtime.updateApplications([app("a"), app("b")], running: [])
        let first = try #require(bar.made.first)
        #expect(first.autosaveName == markers[0])
        runtime.updateApplications([app("b")], running: [])
        #expect(first.autosaveName == markers[0] && first.isVisible)
        #expect(bar.made.count == 3)
        #expect(defaults.integer(forKey: keys[0]) == 55)
        #expect(defaults.bool(forKey: visibleKey))
        runtime.updateApplications([app("a"), app("b")], running: [])
        let restored = try #require(bar.made.first)
        #expect(restored === first && restored.autosaveName == markers[0])
        #expect(restored.isVisible && restored.visibilityHistory.isEmpty)
        groups.remove(iconID: groups.icons[0].id)
        store.setAppStatusGroups(groups)
        #expect(defaults.object(forKey: keys[0]) == nil)
        #expect(defaults.object(forKey: visibleKey) == nil)
        #expect(defaults.integer(forKey: keys[1]) == 55)
        #expect(defaults.integer(forKey: keys[2]) == 55)
        groups.remove(iconID: groups.icons[1].id)
        store.setAppStatusGroups(groups)
        #expect(defaults.object(forKey: keys[2]) == nil)
        let survivor = try #require(bar.made.first { $0.autosaveName == markers[1] })
        menu.stop()
        #expect(survivor.visibilityHistory.isEmpty && survivor.isVisible)
        menu.start()
        runtime.stop()
        #expect(defaults.integer(forKey: keys[1]) == 55)
        menu.stop()
    }

    @Test func groupingAndBottomSummary() throws {
        let suite = "AppStatus.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let text = Localization(defaults: defaults, preferredLanguages: ["en"])
        let runtime = AppStatusRuntime(defaults: defaults)
        var config = AppStatusConfiguration()
        config.bind(.init(id: "three", team: nil, position: 3), to: nil)
        let id = config.icons[0].id
        config.bind(.init(id: "list", team: nil, position: nil), to: id)
        config.bind(.init(id: "center", team: nil, position: 0), to: id)
        config.bind(.init(id: "one", team: nil, position: 1), to: id)
        config.bind(.init(id: "waiting", team: nil, position: 1), to: id)
        config.icons[0].bottomSource = .volume
        runtime.apply(config)
        runtime.updateApplications([app("three"), app("center"), app("one")], running: [])
        var output = try #require(runtime.presentations.first)
        #expect(output.sections.map(\.id) == [0, 1, 3, nil])
        #expect(output.sections.map(\.incomplete) == [false, true, false, false])
        #expect(output.sections[1].rows.map(\.id) == ["one", "waiting"])
        #expect(output.summary(text).contains(text.string(.appGroupsIncomplete)))
        #expect(output.bottomSummary(text) == text.string(.settingsBottomIndicatorSourceVolume) + " · "
            + text.string(.hardwareDetailUnavailable))
        output.bottomPercent = 0
        #expect(output.summary(text).hasSuffix(" · 0%"))
        config.icons[0].bottomSource = .battery
        runtime.apply(config)
        output = try #require(runtime.presentations.first)
        output.bottomPercent = 88
        #expect(output.summary(text).hasSuffix(text.string(.settingsBottomIndicatorSourceBattery) + " · 88%"))
    }

    @Test func reuseAtOccupiedPositionKeepsOriginalChoices() {
        var groups = AppStatusConfiguration()
        var member = AppStatusMember(id: "chat", team: nil, position: 1, signals: [.messages], colors: ["active": .white])
        groups.bind(member, to: nil)
        groups.bind(.init(id: "other", team: nil, position: 0), to: nil)
        let destination = groups.icons[1].id
        member.position = 0
        groups.bind(member, to: destination, confirmed: true, supported: [.running, .messages])
        #expect(groups.icons[0].members.first?.position == 1)
        #expect(groups.icons[0].members.first?.colors["active"] == .white)
        #expect(groups.icons[1].members.last?.position == 0)
    }

    @Test func cachedPortableAndAmbiguousInstallations() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(".build/groups/\(UUID())", isDirectory: true)
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let directory = root.appendingPathComponent("Installed", isDirectory: true)
        let portable = root.appendingPathComponent("Portable.app", isDirectory: true)
        let bin = portable.appendingPathComponent("Contents/MacOS/demo")
        try fm.createDirectory(at: bin.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("fixture".utf8).write(to: bin)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: bin.path)
        let data = try PropertyListSerialization.data(fromPropertyList: [
            "CFBundleIdentifier": "demo.id", "CFBundleVersion": "1", "CFBundleExecutable": "demo"
        ], format: .xml, options: 0)
        try data.write(to: portable.appendingPathComponent("Contents/Info.plist"))
        let cache = root.appendingPathComponent("cache")
        let original = await AppDiscovery(file: cache).scan(directories: [], additional: [portable])
        #expect(original.map(\.url) == [portable])
        let first = directory.appendingPathComponent("First.app", isDirectory: true)
        let second = directory.appendingPathComponent("Second.app", isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try fm.copyItem(at: portable, to: first)
        let restarted = AppDiscovery(file: cache)
        let installed = await restarted.scan(directories: [directory], additional: [])
        #expect(installed.map(\.url) == [first])
        try fm.copyItem(at: portable, to: second)
        #expect(await restarted.scan(directories: [directory], additional: [portable]).isEmpty)
        let again = AppDiscovery(file: cache)
        #expect(await again.scan(directories: [directory], additional: []).isEmpty)
        try fm.removeItem(at: first)
        let recovered = await again.scan(directories: [directory], additional: [])
        #expect(recovered.map(\.url) == [second])
    }
}
