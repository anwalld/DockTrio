import AppKit
import Combine
import Testing
@testable import StatusTrioCore

@MainActor
struct AppStatusOptionsTests {
    private func configuration() -> AppStatusConfiguration {
        var config = AppStatusConfiguration()
        config.bind(.init(id: "demo", team: "TEAM", position: 0), to: nil)
        config.dockID = config.icons[0].id
        return config
    }

    @Test func transferAndValidation() throws {
        var config = configuration()
        var icon = config.icons[0]
        #expect(icon.resolvedIconSize(defaultSize: 18) == 18)
        icon.iconSize = 36
        #expect(icon.resolvedIconSize(defaultSize: 18) == 36)
        icon.setScale(0, at: 0)
        icon.setScale(2, at: 4)
        icon.setScale(.nan, at: 4)
        icon.setScale(1.2, at: 7)
        #expect(icon.slotScales == [0: 0.75, 4: 1.25])
        icon.resize(to: 1)
        icon.resize(to: 4)
        #expect(icon.scale(at: 4) == 1.25)
        for source in AppStatusBottomSource.allCases {
            icon.bottomSource = source
            config.icons[0] = icon
            let value = SettingsPreferenceCatalog.encodeAppGroups(config)
            #expect(SettingsPreferenceCatalog.decodeAppGroups(value) == config)
        }
        icon.resetScales()
        #expect(icon.scale(at: 0) == 1 && icon.scale(at: 4) == 1)
        for invalid in [[-1: 1.0], [7: 1.0], [0: 0.74], [1: 1.26]] {
            config.icons[0].slotScales = invalid
            let encoded = SettingsPreferenceCatalog.encodeAppGroups(config)
            #expect(SettingsPreferenceCatalog.decodeAppGroups(encoded) == nil)
        }
    }

    @Test func sizingCompatibilityAndTransfer() throws {
        var config = configuration()
        var icon = config.icons[0]
        #expect(icon.centerSizePercentage == 1)
        #expect(icon.footerStrokePercentage == 1)
        icon.setScale(0.75, at: 0)
        icon.setScale(1.15, at: 1)
        #expect(icon.centerSizePercentage == nil)
        icon.footerStrokePercentage = nil
        config.icons[0] = icon
        let legacy = SettingsPreferenceCatalog.encodeAppGroups(config)
        let restored = try #require(SettingsPreferenceCatalog.decodeAppGroups(legacy))
        #expect(restored == config)
        icon = restored.icons[0]
        #expect(icon.scale(at: 0) == 0.75)
        #expect(icon.centerSizePercentage == nil)
        icon.setCenterSizePercentage(2)
        icon.setFooterStrokePercentage(0.5)
        #expect(icon.slotScales == [1: 1.15])
        #expect(icon.scale(at: 0) == 1.8)
        #expect(icon.footerStrokePercentage == 0.8)
        config.icons[0] = icon
        let edited = SettingsPreferenceCatalog.encodeAppGroups(config)
        #expect(SettingsPreferenceCatalog.decodeAppGroups(edited) == config)
        for (center, footer) in [(0.99, 1.0), (1.81, 1.0), (1.0, 0.79), (1.0, 1.21)] {
            config.icons[0].centerSizePercentage = center
            config.icons[0].footerStrokePercentage = footer
            let encoded = SettingsPreferenceCatalog.encodeAppGroups(config)
            #expect(SettingsPreferenceCatalog.decodeAppGroups(encoded) == nil)
        }
        icon.resetScales()
        #expect(icon.slotScales.isEmpty)
        #expect(icon.centerSizePercentage == 1)
        #expect(icon.footerStrokePercentage == 1)
    }

    @Test func unreadOptionsAndUncappedSummary() throws {
        var config = configuration()
        let suite = "AppStatus.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let text = Localization(defaults: defaults, preferredLanguages: ["en"])
        let activity = SystemProtectionActivitySnapshot.unavailable(reason: .unsupportedOrMissingState)
        for source in [AppStatusBottomSource.unreadDots, .unreadLength, .none] {
            config.icons[0].bottomSource = source
            config.icons[0].showsUnreadBadge = false
            for degrees in [1.0, 30.0] {
                config.icons[0].unreadDegreesPerItem = degrees
                let encoded = SettingsPreferenceCatalog.encodeAppGroups(config)
                #expect(SettingsPreferenceCatalog.decodeAppGroups(encoded) == config)
            }
            let icon = config.icons[0]
            let unread = AppUnreadMerger().evaluateIcon(
                iconID: icon.id, orderedMemberBundleIDs: ["demo"],
                unreadEnabledBundleIDs: ["demo"], baseEvidence: ["demo": .verifiedCount(137)]
            )
            let scene = IconPresentationMapper.aggregate(icon: icon, rows: [], badge: unread.badge, activity: activity)
            let output = AppStatusPresentation(icon: icon, rows: [], scene: scene, activity: activity, unreadSummary: unread)
            #expect(scene.aggregate?.badge == AggregateSharedBadge.none)
            #expect(output.hasActiveUnread)
            #expect(output.summary(text).contains("137"))
        }
        for invalid in [0.99, 30.01] {
            config.icons[0].unreadDegreesPerItem = invalid
            let encoded = SettingsPreferenceCatalog.encodeAppGroups(config)
            #expect(SettingsPreferenceCatalog.decodeAppGroups(encoded) == nil)
        }
    }

    @Test func legacyBottomMigrates() throws {
        let data = try JSONEncoder().encode(configuration().icons[0])
        var fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        fields["slotScales"] = nil
        fields["unreadDegreesPerItem"] = nil
        fields["showsUnreadBadge"] = nil
        fields["bottomSource"] = nil
        for enabled in [true, false] {
            fields["showsActivity"] = enabled
            let old = try JSONSerialization.data(withJSONObject: fields)
            let icon = try JSONDecoder().decode(AppStatusIcon.self, from: old)
            #expect(icon.bottomSource == (enabled ? .activity : .none))
            #expect(icon.slotScales.isEmpty)
            #expect(icon.showsUnreadBadge)
            #expect(icon.unreadDegreesPerItem == 6)
        }
        fields["bottomSource"] = "invalid"
        let invalid = try JSONSerialization.data(withJSONObject: fields)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(AppStatusIcon.self, from: invalid) }
    }

    @Test func metricsFollowAvailableMembersAndStop() throws {
        let name = "AppStatus.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = SettingsStore(defaults: defaults, systemChargeLimit: { nil })
        let runtime = store.appStatusRuntime
        let snapshots = CurrentValueSubject<StatusSnapshot, Never>(.placeholder)
        let app = DiscoveredApp(id: "demo", name: "Demo", url: URL(fileURLWithPath: "/Examples/demo.app"),
                                team: "TEAM", version: "1", stamp: .distantPast, metadataStamp: .distantPast,
                                executableStamp: .distantPast, executable: "Demo")
        #expect(app.capability(.messages, restricted: false, trusted: { false }) == .permissionRequired)
        #expect(app.capability(.messages, restricted: false, trusted: { true }) == .available)
        #expect(!app.signals.contains(.messages))
        var config = configuration()
        config.icons[0].bottomSource = .volume
        config.icons[0].setScale(1.2, at: 0)
        store.setAppStatusGroups(config)
        runtime.bind(to: store, snapshots: snapshots.eraseToAnyPublisher())
        runtime.updateApplications([app], running: [])
        #expect(runtime.dockScene?.aggregate?.bottomActivity == .unavailable)
        #expect(runtime.dockScene?.aggregate?.artwork.isEmpty == true)
        #expect(runtime.dockScene?.aggregate?.slotScales[0] == 1.2)
        snapshots.send(.init(battery: .init(rawPercentage: 31, isPresent: true, isCharging: false,
                                            isLowPowerMode: false, isConnectedToPower: false),
                             wifi: .placeholder, volume: .init(scalar: 0, isMuted: false, deviceName: nil)))
        #expect(runtime.dockScene?.aggregate?.bottomActivity == .metric(percent: 0))
        config.icons[0].bottomSource = .battery
        store.setAppStatusGroups(config)
        #expect(runtime.presentations.first?.bottomPercent == 31)
        #expect(runtime.dockScene?.aggregate?.bottomActivity == .metric(percent: 31))
        runtime.updateApplications([], running: [])
        #expect(runtime.presentations.first?.bottomPercent == 31)
        #expect(runtime.dockScene?.aggregate?.center == .foldOnlyContainerGlyph)
        runtime.updateApplications([app], running: [])
        config.icons[0].bottomSource = .none
        store.setAppStatusGroups(config)
        #expect(runtime.dockScene?.aggregate?.bottomActivity == .hidden)
        runtime.stop()
        snapshots.send(.placeholder)
        #expect(runtime.presentations.isEmpty)
    }
}
