import Foundation
import Testing
@testable import StatusTrioCore

@MainActor
struct AppStatusSignalGuidanceTests {
    @Test func unreadSourceAndPermissionFollowEvidence() throws {
        let suite = "AppStatus.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let text = Localization(defaults: defaults, preferredLanguages: ["en"])
        let runtime = AppStatusRuntime(defaults: defaults)
        let app = DiscoveredApp(id: "demo", name: "Demo", url: URL(fileURLWithPath: "/Examples/Demo.app"),
                                team: nil, version: "1", stamp: .distantPast, metadataStamp: .distantPast,
                                executableStamp: .distantPast, executable: "demo")
        var config = AppStatusConfiguration()
        config.bind(.init(id: app.id, team: nil, position: 0), to: nil)
        config.icons[0].bottomSource = .unreadDots
        runtime.apply(config)
        runtime.updateApplications([app], running: [app.url])
        var output = try #require(runtime.presentations.first)
        #expect(output.summary(text).contains(text.string(.appGroupsRunning)))
        #expect(output.summary(text).contains(text.string(.appGroupsUnreadOff)))
        #expect(output.bottomSummary(text)?.contains(text.string(.appGroupsEnableSource)) == true)
        #expect(!output.needsBadgePermission)

        config.icons[0].members[0].signals.insert(.messages)
        config.icons[0].bottomSource = .unreadLength
        runtime.apply(config)
        for reason in [AppUnreadUnknownReason.permissionRequired, .permissionNeedsRelaunch, .sourceExpired,
                       .unverifiedSemantics, .notObserved] {
            runtime.updateUnread(.unknown(reason: reason), for: app.id)
            output = try #require(runtime.presentations.first)
            #expect(output.needsBadgePermission == (reason == .permissionRequired))
            #expect(output.bottomSummary(text)?.contains(reason.guidance(text)) == true)
            #expect(output.rows.first?.description(text).contains(reason.guidance(text)) == true)
            #expect(!output.summary(text).contains(text.string(.hardwareDetailUnavailable)))
        }
        runtime.updateUnread(.verifiedCount(0), for: app.id)
        output = try #require(runtime.presentations.first)
        #expect(output.unreadGuidance(text) == nil)
        #expect(output.bottomSummary(text)?.hasSuffix(" · 0") == true)

        config.icons[0].showsUnreadBadge = false
        runtime.apply(config)
        for count in [1, 2] {
            runtime.updateUnread(.verifiedCount(count), for: app.id)
            output = try #require(runtime.presentations.first)
            #expect(output.scene.aggregate?.badge == AggregateSharedBadge.none)
            #expect(output.hasActiveUnread)
            #expect(runtime.presentations.contains { $0.hasActiveUnread })
            #expect(output.bottomSummary(text)?.hasSuffix(" · \(count)") == true)
            if count == 1 { runtime.clear(iconID: output.id) }
            else { runtime.clear() }
            output = try #require(runtime.presentations.first)
            #expect(!output.hasActiveUnread)
            #expect(output.bottomSummary(text)?.hasSuffix(" · 0") == true)
        }

        config.icons[0].members[0].position = nil
        runtime.apply(config)
        output = try #require(runtime.presentations.first)
        #expect(output.rows.first?.description(text) == text.string(.appGroupsListHint))
        #expect(output.unreadGuidance(text) == text.string(.appGroupsEnableSource))
    }
}
