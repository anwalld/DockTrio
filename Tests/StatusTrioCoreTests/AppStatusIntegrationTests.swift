import AppKit
import Combine
import Testing
@testable import StatusTrioCore

@MainActor
struct AppStatusIntegrationTests {
    private func app(_ id: String, team: String = "TEAM") -> DiscoveredApp {
        .init(id: id, name: "Demo", url: URL(fileURLWithPath: "/Examples/\(id).app"),
              team: team, version: "1", stamp: .distantPast, metadataStamp: .distantPast,
              executableStamp: .distantPast, executable: "Demo")
    }

    private func config(_ id: String) -> AppStatusConfiguration {
        var result = AppStatusConfiguration()
        result.bind(.init(id: id, team: "TEAM", position: 0), to: nil)
        result.dockID = result.icons[0].id
        return result
    }

    @Test func surfacesAndRemoval() throws {
        let name = "AppStatus.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let runtime = AppStatusRuntime(defaults: defaults)
        let first = app("a"), second = app("b")
        var groups = config("a")
        groups.bind(.init(id: "b", team: "TEAM", position: 2), to: groups.dockID)
        runtime.apply(groups)
        runtime.updateApplications([first, second], running: [first.url])
        let previous = try #require(runtime.dockScene)
        #expect(previous == runtime.presentations.first?.scene)
        #expect(previous.aggregate?.points[1] == .filled(color: AppCondition.stopped.color))
        runtime.updateApplications([first, second], running: [first.url, second.url])
        let next = try #require(runtime.dockScene)
        #expect(next == runtime.presentations.first?.scene)
        #expect(next.aggregate?.points[1] == .filled(color: AppCondition.active.color))
        #expect(next.aggregate?.center == previous.aggregate?.center)
        let key = DockIconRenderKey(scene: previous, backgroundStyle: .light, pixelLength: 128)
        let changed = DockIconRenderKey(scene: next, backgroundStyle: .light, pixelLength: 128)
        #expect(key != changed)
        let before = try #require(DockIconRenderer.image(scene: previous, backgroundStyle: .light, pixelLength: 128))
        let after = try #require(DockIconRenderer.image(scene: next, backgroundStyle: .light, pixelLength: 128))
        #expect(before.tiffRepresentation != after.tiffRepresentation)
        #expect(StatusIconRenderer.image(scene: next, size: 18, scale: 2) != nil)
        runtime.updateApplications([app("a", team: "OTHER")], running: [first.url])
        #expect(runtime.dockScene?.aggregate?.center == .foldOnlyContainerGlyph)
        #expect(runtime.presentations.first?.available == false)
        runtime.updateApplications([first], running: [])
        #expect(runtime.dockScene?.aggregate?.center == .statusDisc(color: AppCondition.stopped.color, symbolName: nil))
        groups.remove(iconID: groups.icons[0].id)
        runtime.apply(groups)
        #expect(runtime.dockScene == nil)
        #expect(runtime.presentations.isEmpty)
    }

    @Test func localClearAcrossRestartAndNoExport() throws {
        let name = "AppStatus.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = SettingsStore(defaults: defaults, systemChargeLimit: { nil })
        var groups = config("one")
        groups.bind(.init(id: "two", team: "TEAM", position: 0), to: groups.dockID)
        for i in 0...1 { groups.icons[0].members[i].signals.insert(.messages) }
        store.setAppStatusGroups(groups)
        let restored = SettingsStore(defaults: defaults, systemChargeLimit: { nil })
        #expect(restored.appStatusGroups == groups)
        let runtime = store.appStatusRuntime
        runtime.apply(groups)
        runtime.updateApplications([app("one"), app("two")], running: [])
        runtime.updateUnread(.verifiedCount(10), for: "one")
        runtime.updateUnread(.verifiedCount(5), for: "two")
        let before = try #require(runtime.dockScene)
        #expect(before.aggregate?.badge == .count(rawTotal: 15))
        runtime.clear(iconID: groups.dockID, app: "one")
        #expect(runtime.dockScene?.aggregate?.badge == .count(rawTotal: 5))
        runtime.clear()
        let fresh = AppStatusRuntime(defaults: defaults)
        fresh.apply(groups)
        fresh.updateApplications([app("one"), app("two")], running: [])
        fresh.updateUnread(.verifiedCount(10), for: "one")
        fresh.updateUnread(.verifiedCount(5), for: "two")
        #expect(fresh.dockScene?.aggregate?.badge == AggregateSharedBadge.none)
        fresh.updateUnread(.verifiedCount(6), for: "two")
        #expect(fresh.dockScene?.aggregate?.badge == .count(rawTotal: 16))
        #expect(fresh.dockScene?.aggregate?.points == before.aggregate?.points)
        #expect(fresh.dockScene != before)
        let exported = SettingsPreferenceCatalog.snapshot(store)
        #expect(exported["appStatus.localAcknowledgments"] == nil)
        #expect(SettingsPreferenceCatalog.decodeAppGroups(try #require(exported[AppStatusConfiguration.key])) == groups)
    }

    @Test func transferConflictOverwriteUndoAndDamagedReference() throws {
        let name = "AppStatus.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = SettingsStore(defaults: defaults, systemChargeLimit: { nil })
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(".build/groups/\(name)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = SettingsTransferSession(store: store, localization: Localization(defaults: defaults),
                                              backupDirectory: directory)
        let original = config("first"), incoming = config("second")
        store.setAppStatusGroups(original)
        func document(_ value: AppStatusConfiguration) throws -> Data {
            try SettingsTransferDocument(appVersion: "1", preferences: [
                AppStatusConfiguration.key: SettingsPreferenceCatalog.encodeAppGroups(value)
            ]).encoded()
        }
        let preview = try session.stageImport(document(incoming))
        #expect(preview.skippedGroupNumbers == [1])
        #expect(store.appStatusGroups == original)
        try session.applyImport()
        #expect(store.appStatusGroups == original)

        let second = incoming.icons[0]
        let compatible = AppStatusConfiguration(
            icons: [AppStatusIcon(id: second.id, number: 2, pointCount: second.pointCount, members: second.members)],
            nextNumber: 3, dockID: second.id
        )
        let merge = try session.stageImport(document(compatible))
        #expect(merge.skippedGroupNumbers.isEmpty)
        #expect(store.appStatusGroups == original)
        try session.applyImport()
        #expect(store.appStatusGroups.icons.map(\.number) == [1, 2])
        #expect(store.appStatusGroups.nextNumber == 3)
        #expect(store.appStatusGroups.dockID == original.dockID)
        #expect(store.appStatusGroups.owner(of: "second")?.id == incoming.dockID)
        let repeated = try session.stageImport(document(compatible))
        #expect(repeated.skippedGroupNumbers == [2])
        session.cancelImport()
        try session.undoImport()
        #expect(store.appStatusGroups == original)
        try session.stageImport(document(incoming))
        session.selectGroupReplacement(true)
        try session.applyImport()
        #expect(store.appStatusGroups == incoming)
        try session.undoImport()
        #expect(store.appStatusGroups == original)
        var invalid = incoming
        invalid.dockID = UUID()
        let bad = try session.stageImport(document(invalid), replaceGroups: true)
        #expect(!bad.warnings.isEmpty)
        try session.applyImport()
        #expect(store.appStatusGroups == original)
    }

    @Test func stableRankingAndEventExpiry() {
        var tasks = AppTaskResults()
        let earlier = UUID(), later = UUID()
        let complete = AppObservation(condition: .completed, sequence: 2)
        let failed = AppObservation(condition: .error, sequence: 1)
        tasks.finish(id: earlier, app: "x", outcome: complete, recovery: .acknowledge, now: 0.2)
        tasks.finish(id: earlier, app: "x", outcome: complete, recovery: .acknowledge, now: 0.3)
        tasks.finish(id: later, app: "x", outcome: failed, recovery: .delayed(1), now: 0.5)
        tasks.finish(id: UUID(), app: "x", outcome: failed, recovery: .immediate, now: 0.5)
        #expect(tasks.results.count == 2)
        func dominant() -> AppObservation {
            AppStatusRow(member: .init(id: "x", team: nil, position: 0), app: nil,
                         observations: [.unknown], unread: nil, results: tasks.results).dominant
        }
        #expect(dominant() == failed)
        tasks.expire(at: 1.6)
        #expect(dominant() == complete)
        tasks.acknowledge(earlier)
        #expect(dominant() == .unknown)
        #expect(!complete.outranks(complete))
        #expect(AppObservation(condition: .completed, sequence: 3).outranks(complete))
    }

    @Test func discoveryIsLocalAndIncremental() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(".build/groups/\(UUID())", isDirectory: true)
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let bundle = root.appendingPathComponent("Demo.app", isDirectory: true)
        let info = bundle.appendingPathComponent("Contents/Info.plist")
        let bin = bundle.appendingPathComponent("Contents/MacOS/demo")
        try fm.createDirectory(at: bin.deletingLastPathComponent(), withIntermediateDirectories: true)
        func install(version: String) throws {
            let data = try PropertyListSerialization.data(fromPropertyList: [
                "CFBundleIdentifier": "demo.id", "CFBundleVersion": version, "CFBundleExecutable": "demo",
                "CFBundleURLTypes": [["CFBundleURLSchemes": ["demo"]]]
            ], format: .xml, options: 0)
            try data.write(to: info, options: .atomic)
        }
        try install(version: "1")
        let file = root.appendingPathComponent("cache")
        let scanner = AppDiscovery(file: file)
        let incomplete = await scanner.scan(directories: [root], additional: [])
        #expect(incomplete.isEmpty)
        try Data("fixture".utf8).write(to: bin)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: bin.path)
        let first = await scanner.scan(directories: [root], additional: [])
        #expect(first.first?.signals == [.running])
        let next = await scanner.scan(directories: [root], additional: [bundle])
        #expect(next == first)
        #expect(await scanner.inspections == 1)
        let restarted = AppDiscovery(file: file)
        let offline = await restarted.scan(directories: [root], additional: [])
        #expect(offline == first)
        #expect(await restarted.inspections == 0)
        try install(version: "2")
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(2)], ofItemAtPath: info.path)
        let updated = await restarted.scan(directories: [root], additional: [])
        #expect(updated.first?.version == "2")
        #expect(await restarted.inspections == 1)
        let portable = await AppDiscovery().scan(directories: [], additional: [bundle])
        #expect(portable == updated)
        let external = root.appendingPathComponent("Portable/Demo.app", isDirectory: true)
        try fm.createDirectory(at: external.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.copyItem(at: bundle, to: external)
        let both = await restarted.scan(directories: [root], additional: [external])
        #expect(both == updated)
        #expect(await restarted.scan(directories: [root], additional: []) == updated)
        try fm.removeItem(at: bundle)
        #expect(await restarted.scan(directories: [root], additional: []).isEmpty)
    }

    @Test func separateMenuHandlesAndTextOnlyChanges() throws {
        let suite = "AppStatus.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults, systemChargeLimit: { nil })
        let bar = MenuBarInstancesControllerTests.FakeBar()
        let text = Localization(defaults: defaults, preferredLanguages: ["en"])
        let menu = AppStatusMenu(store: store, text: text, provider: bar, settings: {}, dismiss: {})
        var groups = config("a")
        groups.bind(.init(id: "b", team: "TEAM", position: nil), to: nil)
        groups.icons[0].members[0].colors = ["active": .white, "stopped": .white]
        let runtime = store.appStatusRuntime
        runtime.apply(groups)
        runtime.updateApplications([app("a"), app("b")], running: [])
        let stopped = runtime.presentations
        menu.sync(stopped)
        #expect(bar.made.count == 2)
        #expect(bar.made[0].autosaveName != bar.made[1].autosaveName)
        #expect(bar.made[0].image != nil)
        #expect(bar.made[0].length == 24)
        #expect(bar.made[0].image?.size.height == 24 + StatusIconRenderer.menuBarArtworkBottomPad)
        #expect(!bar.made[0].hasRemovalBehavior)
        #expect(stopped[1].scene.aggregate?.center == .foldOnlyContainerGlyph)
        runtime.updateApplications([app("a"), app("b")], running: [app("a").url])
        menu.sync(runtime.presentations)
        #expect(stopped[0].summary(text) != runtime.presentations[0].summary(text))
        #expect(stopped[0].scene == runtime.presentations[0].scene)
        #expect(bar.made[0].imageAssignmentCount == 1)

        // Per-icon custom size overrides Trio's main icon size while uncustomized icons follow `store.iconSize`.
        groups.icons[0].iconSize = 30
        runtime.apply(groups)
        menu.sync(runtime.presentations)
        #expect(bar.made[0].length == 30)
        #expect(bar.made[1].length == 24)
        menu.start()
        store.iconSize = 28
        #expect(bar.made[0].length == 30)
        #expect(bar.made[1].length == 28)

        menu.sync([runtime.presentations[1]])
        #expect(!bar.made[0].isVisible)
        #expect(bar.made[1].isVisible)
        menu.stop()
        #expect(bar.made[1].isVisible)
    }

    @Test func sharedPointPriorityAndTaskAcknowledgment() throws {
        let suite = "AppStatus.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let runtime = AppStatusRuntime(defaults: defaults)
        var groups = config("a")
        groups.bind(.init(id: "b", team: "TEAM", position: 0), to: groups.dockID)
        for i in 0...1 { groups.icons[0].members[i].signals = [.running, .task, .messages] }
        runtime.apply(groups)
        runtime.updateApplications([app("a"), app("b")], running: [])
        let id = UUID(), error = UUID()
        runtime.updateUnread(.verifiedCount(10), for: "a")
        runtime.finishTask(id: id, app: "a", outcome: .completed, recovery: .acknowledge)
        runtime.finishTask(id: error, app: "b", outcome: .error, recovery: .acknowledge)
        runtime.finishTask(id: error, app: "b", outcome: .error, recovery: .acknowledge)
        #expect(runtime.presentations[0].rows.map { $0.results.count } == [1, 1])
        #expect(runtime.dockScene?.aggregate?.center == .statusDisc(color: AppCondition.error.color, symbolName: nil))
        runtime.acknowledge(error)
        #expect(runtime.dockScene?.aggregate?.center == .statusDisc(color: AppCondition.completed.color, symbolName: nil))
        #expect(runtime.dockScene?.aggregate?.badge == .count(rawTotal: 10))
        #expect(runtime.presentations[0].rows[1].incomplete)
        runtime.stop()
    }

    @Test func activityArcAndBadgeInvalidateVisibleCache() {
        var icon = config("app").icons[0]
        icon.showsActivity = true
        func scene(_ count: Int, badge: AggregateSharedBadge) -> IconSceneState {
            let sources = (0..<count).map { index in
                SystemProtectionActiveSource(identityKey: "\(index)", bundleIdentifier: nil, displayName: "\(index)", accessKinds: [.eventTap])
            }
            return IconPresentationMapper.aggregate(icon: icon, rows: [], badge: badge,
                activity: .verified(sources: sources, capturedAtMonotonic: 0))
        }
        let first = scene(3, badge: .none), next = scene(8, badge: .none)
        #expect(first.aggregate?.bottomActivity == .activeSources(activeCount: 3, isSaturated: false))
        // Eight sources now render eight dots, beyond the old six-source arc cap.
        #expect(next.aggregate?.bottomActivity == .activeSources(activeCount: 8, isSaturated: false))
        #expect(next.aggregate?.activityKinds.count == 8)
        let overflow = scene(101, badge: .none)
        #expect(overflow.aggregate?.bottomActivity == .activeSources(activeCount: 101, isSaturated: true))
        #expect(overflow.aggregate?.activityKinds.count == 99)
        let all = [first, next, scene(8, badge: .dot), scene(8, badge: .count(rawTotal: 120))]
        #expect(Set(all.map { DockIconRenderKey(scene: $0, backgroundStyle: .dark, pixelLength: 128) }).count == 4)
        #expect(scene(8, badge: .count(rawTotal: 140)) == all.last)
    }

    @Test func invalidatesResultsWhenAnAppIsReplaced() throws {
        let suite = "AppStatus.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let runtime = AppStatusRuntime(defaults: defaults)
        let original = app("demo")
        var groups = config(original.id)
        groups.icons[0].members[0].signals = [.messages, .task]
        runtime.apply(groups)
        runtime.updateApplications([original], running: [original.url])
        runtime.updateUnread(.verifiedCount(12), for: original.id)
        runtime.finishTask(id: UUID(), app: original.id, outcome: .error, recovery: .acknowledge)
        #expect(runtime.dockScene?.aggregate?.badge == .count(rawTotal: 12))
        #expect(runtime.presentations[0].rows[0].results.count == 1)
        runtime.updateApplications([], running: [])
        runtime.updateUnread(.verifiedCount(13), for: original.id)
        runtime.finishTask(id: UUID(), app: original.id, outcome: .error, recovery: .acknowledge)
        #expect(runtime.dockScene?.aggregate?.center == .foldOnlyContainerGlyph)
        #expect(runtime.dockScene?.aggregate?.badge == AggregateSharedBadge.none)
        #expect(runtime.presentations[0].icon == groups.icons[0])
        runtime.updateApplications([app("demo", team: "OTHER")], running: [original.url])
        #expect(!runtime.presentations[0].available)
        runtime.updateApplications([original], running: [])
        #expect(runtime.dockScene?.aggregate?.badge == AggregateSharedBadge.none)
        #expect(runtime.dockScene?.aggregate?.center == .statusDisc(color: AppCondition.stopped.color, symbolName: nil))
        #expect(runtime.presentations[0].rows[0].observations.map(\.condition) == [.stopped, .unknown])
        #expect(runtime.presentations[0].rows[0].incomplete)
        #expect(runtime.presentations[0].rows[0].results.isEmpty)
        #expect(original.configurableConditions == [.active, .stopped])
        groups.icons[0].members[0].signals = [.running]
        groups.icons[0].members[0].colors["stopped"] = .white
        runtime.apply(groups)
        #expect(runtime.dockScene?.aggregate?.center == .statusDisc(color: .white, symbolName: nil))
        groups.icons[0].members[0].colors = [:]
        runtime.apply(groups)
        #expect(runtime.dockScene?.aggregate?.center == .statusDisc(color: AppCondition.stopped.color, symbolName: nil))
    }

    @Test func tunnelRequiresCurrentProviderAndInterface() async {
        let report = MihomoTunnelInfo(provider: "Clash Verge", device: "utun7", isEnabled: true)
        let other = MihomoTunnelInfo(provider: "other", device: "utun7", isEnabled: true)
        #expect(await AppStatusRuntime.connection(nil, interfaces: { ["utun7"] }) == .unknown)
        #expect(await AppStatusRuntime.connection(other, interfaces: { ["utun7"] }) == .unknown)
        #expect(await AppStatusRuntime.connection(report, interfaces: { ["utun8"] }) == .unknown)
        #expect(await AppStatusRuntime.connection(report, interfaces: { ["utun7"] }) == .tunnel)
    }

    @Test func tunnelDemandSurvivesDockRemovalAndRejectsLateResults() async throws {
        let suite = "AppStatus.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults, systemChargeLimit: { nil })
        let reader = ControlledTunnelReader()
        let runtime = AppStatusRuntime(defaults: defaults, tunnelReader: reader, interfaces: { ["utun7"] })
        defer { runtime.stop() }
        let target = app("io.github.clash-verge-rev.clash-verge-rev", team: "JPH3Z7PPBB")
        #expect(target.configurableConditions == [.active, .stopped, .tunnel])
        #expect(target.capability(.connection, restricted: false) == .available)
        #expect(target.capability(.connection, restricted: true) == .permissionRequired)
        #expect(target.capability(.running, restricted: true) == .available)
        #expect(app("other").capability(.connection, restricted: true) == .unsupported)
        var groups = config(target.id)
        groups.icons[0].members[0] = .init(id: target.id, team: target.team, position: 0, signals: [.connection])
        store.setAppStatusGroups(groups)
        runtime.bind(to: store)
        runtime.updateApplications([target], running: [])
        #expect(await reader.count == 0)
        runtime.updateApplications([target], running: [target.url])
        for _ in 0..<200 where await reader.count == 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await reader.count == 1)
        groups.dockID = nil
        store.setAppStatusGroups(groups)
        #expect(runtime.dockScene == nil)
        #expect(await reader.count == 1)
        await reader.respond()
        for _ in 0..<200 where runtime.presentations[0].rows[0].dominant.condition != .tunnel {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(runtime.presentations[0].rows[0].dominant.condition == .tunnel)
        runtime.updateApplications([target], running: [])
        runtime.updateApplications([target], running: [target.url])
        for _ in 0..<200 where await reader.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await reader.count == 2)
        store.setAppStatusGroups(.init())
        await reader.respond()
        for _ in 0..<200 where await reader.cancellations == 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await reader.cancellations == 1)
        #expect(runtime.presentations.isEmpty)
        runtime.stop()
        store.setAppStatusGroups(groups)
        #expect(runtime.presentations.isEmpty)
    }

    @Test func activitySnapshotDemandZeroSourcesAndExpiryRecovery() async throws {
        let suite = "AppStatus.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults, systemChargeLimit: { nil })
        let box = ControlledActivityBox()
        let runtime = AppStatusRuntime(
            defaults: defaults,
            activityReader: { box.next() },
            supportsActivitySnapshot: { true }
        )
        defer { runtime.stop() }

        let target = app("demo.activity")
        var groups = config(target.id)
        groups.icons[0].showsActivity = false
        store.setAppStatusGroups(groups)
        runtime.bind(to: store)
        runtime.updateApplications([target], running: [target.url])
        #expect(box.reads == 0)

        // Enable `showsActivity` with verified 0 active sources -> bottom visual is `.activeSources(0, false)`, not `.unavailable`.
        box.set(.verified(sources: [], capturedAtMonotonic: SystemProtectionActivityReader.currentMonotonicSeconds()))
        groups.icons[0].showsActivity = true
        store.setAppStatusGroups(groups)
        for _ in 0..<200 where runtime.presentations.first?.activity.verifiedCount != 0 {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(runtime.presentations.first?.activity.verifiedCount == 0)
        #expect(runtime.presentations.first?.scene.aggregate?.bottomActivity == .activeSources(activeCount: 0, isSaturated: false))

        // Simulate stale/expired snapshot followed by fresh snapshot with identical sources -> must recover & republish.
        let src = SystemProtectionActiveSource(
            identityKey: "bundle:com.filee.app",
            bundleIdentifier: "com.filee.app",
            displayName: "Filee",
            accessKinds: [.eventTap]
        )
        groups.icons[0].showsActivity = false
        store.setAppStatusGroups(groups)
        box.set(.verified(sources: [src], capturedAtMonotonic: SystemProtectionActivityReader.currentMonotonicSeconds() - 120))
        groups.icons[0].showsActivity = true
        store.setAppStatusGroups(groups)
        // The detached reader increments its count before the main actor validates and publishes the sample.
        for _ in 0..<200 where runtime.presentations.first?.activity != .unavailable(reason: .snapshotExpired) {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(runtime.presentations.first?.activity == .unavailable(reason: .snapshotExpired))

        // Restart demand with fresh timestamp for the same `[src]` -> recovers from expired state immediately.
        groups.icons[0].showsActivity = false
        store.setAppStatusGroups(groups)
        box.set(.verified(sources: [src], capturedAtMonotonic: SystemProtectionActivityReader.currentMonotonicSeconds()))
        groups.icons[0].showsActivity = true
        store.setAppStatusGroups(groups)
        for _ in 0..<200 where runtime.presentations.first?.activity.verifiedCount != 1 {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(runtime.presentations.first?.activity.verifiedSources == [src])
    }
}

private final class ControlledActivityBox: @unchecked Sendable {
    private let lock = NSLock()
    private var snapshot: SystemProtectionActivitySnapshot = .unavailable(reason: .unsupportedOrMissingState)
    private var readCount = 0

    var reads: Int {
        lock.lock()
        defer { lock.unlock() }
        return readCount
    }

    func set(_ value: SystemProtectionActivitySnapshot) {
        lock.lock()
        snapshot = value
        lock.unlock()
    }

    func next() -> SystemProtectionActivitySnapshot {
        lock.lock()
        defer { lock.unlock() }
        readCount += 1
        return snapshot
    }
}

private actor ControlledTunnelReader: MihomoTunnelReading {
    private(set) var count = 0
    private(set) var cancellations = 0
    private var pending: CheckedContinuation<Void, Never>?
    func read() async -> MihomoTunnelInfo? {
        count += 1
        await withCheckedContinuation { pending = $0 }
        if Task.isCancelled { cancellations += 1 }
        return .init(provider: "Clash Verge", device: "utun7", isEnabled: true)
    }
    func respond() {
        pending?.resume()
        pending = nil
    }
}

extension AppStatusIntegrationTests {
    @Test func addingAtRingPointShowsMembersOnceAndAllowsIndependentHiding() throws {
        var groups = config("chat")
        let id = groups.icons[0].id
        let panel = groups.icons[0].panelMembers.map(\.id)
        groups.icons[0].members[0].colors["active"] = .white
        let reused = groups.addAtPosition(app("chat"), slot: 3, in: id)
        #expect(reused)
        #expect(groups.icons[0].members.count == 1)
        let chat = groups.icons[0].members[0]
        #expect(chat.occupies(0) && chat.occupies(3))
        #expect(chat.color(for: .active) == .white)
        let saved = groups
        let duplicate = groups.addAtPosition(app("chat"), slot: 3, in: id)
        #expect(!duplicate)
        let wrongTeam = groups.addAtPosition(app("chat", team: "OTHER"), slot: 1, in: id)
        #expect(!wrongTeam)
        let invalidSlot = groups.addAtPosition(app("chat"), slot: 5, in: id)
        #expect(!invalidSlot)
        #expect(groups == saved)
        let shared = groups.addAtPosition(app("mail"), slot: 3, in: id)
        #expect(shared)
        #expect(groups.icons[0].members.filter { $0.occupies(3) }.count == 2)
        #expect(groups.icons[0].panelMembers.map(\.id) == panel + ["mail"])
        groups.removePanelApp("chat", from: id)
        #expect(groups.icons[0].panelMembers.map(\.id) == ["mail"])
        #expect(groups.icons[0].members[0].occupies(3))
        let data = try JSONEncoder().encode(groups)
        let decoded = try #require(AppStatusConfiguration.decode(data))
        #expect(decoded.icons[0].panelMembers.map(\.id) == ["mail"])
        groups.addPanelApp(chat, to: id)
        #expect(groups.icons[0].panelMembers.map(\.id) == ["mail", "chat"])
    }

    @Test func unreadColorFollowsOnlyConfirmedUnclearedMemberOnBothSurfaces() throws {
        let name = "AppStatus.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let runtime = AppStatusRuntime(defaults: defaults)
        defer { runtime.stop() }
        let chat = app("chat")
        var groups = config(chat.id)
        groups.icons[0].members[0].signals.insert(.messages)
        groups.icons[0].members[0].additionalPositions = [1]
        groups.icons[0].members[0].colors["attention"] = .white
        runtime.apply(groups)
        runtime.updateApplications([chat], running: [chat.url])
        func check(_ color: IconRGBA) {
            let scene = runtime.presentations.first?.scene
            #expect(runtime.dockScene == scene)
            #expect(scene?.aggregate?.center == .statusDisc(color: color, symbolName: nil))
            #expect(scene?.aggregate?.points.first == .filled(color: color))
        }
        for evidence in [AppUnreadEvidence.verifiedCount(0), .unknown(reason: .permissionRequired)] {
            runtime.updateUnread(evidence, for: chat.id)
            check(AppCondition.active.color)
        }
        runtime.updateUnread(.unreadUnknownCount, for: chat.id)
        check(.white)
        runtime.updateUnread(.verifiedCount(2), for: chat.id)
        check(.white)
        runtime.clear(iconID: groups.icons[0].id, app: chat.id)
        check(AppCondition.active.color)
        groups.icons[0].members[0].signals = [.running]
        runtime.apply(groups)
        check(AppCondition.active.color)
    }

    @Test func sharedAppClearDoesNotLeakAcrossOtherSources() throws {
        let name = "AppStatus.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let runtime = AppStatusRuntime(defaults: defaults)
        defer { runtime.stop() }
        let shared = AppStatusMember(id: "chat", team: "TEAM", position: 0, signals: [.messages])
        var groups = AppStatusConfiguration()
        for other in ["qq", "mail"] {
            groups.bind(shared, to: nil)
            groups.bind(.init(id: other, team: "TEAM", position: 1, signals: [.messages]), to: groups.icons.last?.id)
        }
        groups.icons[1].unreadDotOnly = true
        runtime.apply(groups)
        runtime.updateApplications([app("chat"), app("qq"), app("mail")], running: [])
        runtime.updateUnread(.verifiedCount(8), for: "chat")
        runtime.updateUnread(.verifiedCount(2), for: "qq")
        runtime.updateUnread(.verifiedCount(5), for: "mail")
        func badges() -> [AggregateSharedBadge] { runtime.presentations.compactMap { $0.unreadSummary?.badge } }
        #expect(badges() == [.count(rawTotal: 10), .count(rawTotal: 13)])
        #expect(runtime.presentations.last?.scene.aggregate?.badge == .dot)
        runtime.clear(iconID: groups.icons[0].id, app: shared.id)
        #expect(badges() == [.count(rawTotal: 2), .count(rawTotal: 5)])
        runtime.updateUnread(.verifiedCount(9), for: "chat")
        #expect(badges() == [.count(rawTotal: 11), .count(rawTotal: 14)])
        runtime.clear()
        runtime.updateUnread(.verifiedCount(10), for: "chat")
        #expect(badges() == [.count(rawTotal: 10), .count(rawTotal: 10)])
        groups.icons[0].members[0].signals = [.running]
        runtime.apply(groups)
        runtime.updateUnread(.verifiedCount(11), for: "chat")
        #expect(badges() == [.none, .count(rawTotal: 11)])
        groups.icons[1].showsInMenuBar = false
        runtime.apply(groups)
        runtime.updateUnread(.verifiedCount(12), for: "chat")
        #expect(badges() == [.none, .none])
    }

    @Test func batterySubscriptionIsSharedUntilLastVisibleSurfaceLeaves() throws {
        let name = "AppStatus.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = SettingsStore(defaults: defaults, systemChargeLimit: { nil })
        let runtime = store.appStatusRuntime
        defer { runtime.stop() }
        var starts = 0, stops = 0
        let source = PassthroughSubject<StatusSnapshot, Never>()
        let metrics = source.handleEvents(receiveSubscription: { _ in starts += 1 }, receiveCancel: { stops += 1 })
        runtime.bind(to: store, snapshots: metrics.eraseToAnyPublisher())
        var groups = AppStatusConfiguration()
        for _ in 1...3 { groups.createIcon(bottom: .battery) }
        groups.dockID = groups.icons.last?.id
        store.showsDockIcon = true
        store.setAppStatusGroups(groups)
        #expect(starts == 1)
        for i in groups.icons.indices {
            groups.icons[i].showsInMenuBar = false
            store.setAppStatusGroups(groups)
            #expect(starts == 1 && stops == 0)
        }
        store.showsDockIcon = false
        #expect(stops == 1)
        groups.icons[0].showsInMenuBar = true
        store.setAppStatusGroups(groups)
        #expect(starts == 2)
        runtime.stop()
        #expect(stops == 2)
    }
}
