import ApplicationServices
import Foundation
import Testing
@testable import StatusTrioCore

struct AppStatusSignalRecoveryTests {
    @MainActor @Test func legacyBindingsKeepRunningAndUnknownSignalsSeparate() throws {
        let suite = "AppStatus.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let runtime = AppStatusRuntime(defaults: defaults)
        defer { runtime.stop() }
        let app = DiscoveredApp(id: "io.github.clash-verge-rev.clash-verge-rev", name: "Demo",
                                url: URL(fileURLWithPath: "/Examples/Demo.app"), team: "JPH3Z7PPBB",
                                version: "1", stamp: .distantPast, metadataStamp: .distantPast,
                                executableStamp: .distantPast, executable: "Demo")
        var groups = AppStatusConfiguration()
        groups.bind(.init(id: app.id, team: app.team, position: 0, signals: [.messages]), to: nil)
        groups.dockID = groups.icons[0].id
        groups.icons[0].bottomSource = .unreadDots
        runtime.apply(groups)
        runtime.updateApplications([app], running: [app.url])
        runtime.updateUnread(.unknown(reason: .permissionRequired), for: app.id)
        let row = try #require(runtime.presentations.first?.rows.first)
        #expect(row.member.signals == [.messages])
        #expect(row.observationSignals == [.running])
        #expect(row.dominant.condition == .active)
        #expect(row.incomplete)
        #expect(runtime.dockScene?.aggregate?.bottomActivity == .unavailable)
        runtime.updateUnread(.verifiedCount(4), for: app.id)
        #expect(runtime.dockScene?.aggregate?.bottomActivity == .unreadDots(count: 4))
        #expect(runtime.presentations.first?.rows.first?.incomplete == false)
        groups.icons[0].members[0].signals = [.connection, .media]
        runtime.apply(groups)
        let changed = try #require(runtime.presentations.first?.rows.first)
        #expect(changed.observationSignals == [.running, .connection, .media])
        #expect(changed.observations.map(\.condition) == [.active, .unknown, .unknown])
        #expect(changed.incomplete)
        #expect(runtime.dockScene?.aggregate?.bottomActivity == .unavailable)
        #expect(runtime.dockScene?.aggregate?.badge == AggregateSharedBadge.none)
        #expect(runtime.dockScene == runtime.presentations.first?.scene)
        #expect(AppStatusRuntime.badgeApplications(members: [changed.member], apps: [app]).isEmpty)
        groups.icons[0].members[0].position = nil
        runtime.apply(groups)
        #expect(runtime.presentations.first?.rows.first?.observations.isEmpty == true)
    }

    @Test func verifiedTunnelWinsSimultaneousRunningObservation() {
        let row = AppStatusRow(member: .init(id: "app", team: nil, position: 0, signals: [.connection]),
                               app: nil, observations: [.init(condition: .active, sequence: 2),
                                                       .init(condition: .tunnel, sequence: 2)],
                               unread: nil, results: [])
        #expect(row.dominant.condition == .tunnel)
    }

    @Test func dockScanKeepsIndependentResultsAndRejectsAmbiguityAndRevocation() {
        let url = URL(fileURLWithPath: "/Applications/Test App.app")
        let other = URL(fileURLWithPath: "/Applications/Other.app")
        func scan(last: AXError, trusted: Bool = true) -> AppUnreadEvidence? {
            AppStatusDockBadgeReader.scan(["selected": url], dock: 0, prepare: { item in
                item == 3 ? .invalidUIElement : .success
            }, attribute: { item, key in
                switch key {
                case kAXChildrenAttribute: return (.success, item == 0 ? [1] : [2, 3, 4, 5])
                case kAXRoleAttribute: return (.success, kAXListRole)
                case kAXSubroleAttribute: return (.success, kAXApplicationDockItemSubrole)
                case kAXURLAttribute:
                    if item == 5 { return (last, url) }
                    if item == 4 { return (.success, other) }
                    return (.success, url.absoluteString)
                case "AXStatusLabel":
                    #expect(item == 2)
                    return (.success, "7")
                default:
                    Issue.record("Unexpected AX attribute")
                    return (.attributeUnsupported, nil)
                }
            }, trusted: { trusted })["selected"]
        }
        #expect(scan(last: .cannotComplete) == .verifiedCount(7))
        #expect(scan(last: .success) == .unknown(reason: .notObserved))
        #expect(scan(last: .apiDisabled, trusted: false) == .unknown(reason: .permissionRequired))
        #expect(scan(last: .apiDisabled) == .unknown(reason: .permissionNeedsRelaunch))
    }
}

extension AppStatusSignalRecoveryTests {
    @Test func confirmedZeroAfterUnreadableClearLetsNextDotLiftTheGroup() {
        let icon = UUID()
        let ids = ["a", "b"]
        for label in ["•", "99+"] {
            var merger = AppUnreadMerger()
            var values: [String: AppUnreadEvidence] = ["a": .verifiedCount(10), "b": .unknown(reason: .notObserved)]
            merger.clearWholeIcon(iconID: icon, memberBundleIDs: ids, currentBaseEvidence: values)
            values["b"] = .verifiedCount(0)
            merger.reconcileEvidence(byBundle: values, iconMembers: [icon: ids])
            #expect(merger.clearState.memberBaselines["a"]?.baselineCount == 10)
            values["b"] = AppStatusDockBadgeReader.evidence(status: .success, label: label)
            merger.reconcileEvidence(byBundle: values, iconMembers: [icon: ids])
            let result = merger.evaluateIcon(iconID: icon, orderedMemberBundleIDs: ids,
                                             unreadEnabledBundleIDs: Set(ids), baseEvidence: values)
            #expect(result.badge == .dot)
            #expect(result.memberDetails.allSatisfy { !$0.isClearedLocally })
            #expect(merger.clearState.activeIconClears.isEmpty)
        }
    }

    @MainActor @Test func deletionAndTeamChangesForgetClearsButAbsenceAndMigrationRetainThem() throws {
        let suite = "AppStatus.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let runtime = AppStatusRuntime(defaults: defaults)
        defer { runtime.stop() }
        func application(_ team: String) -> DiscoveredApp {
            DiscoveredApp(id: "chat", name: "Chat", url: URL(fileURLWithPath: "/Examples/Chat.app"),
                          team: team, version: "1", stamp: .distantPast, metadataStamp: .distantPast,
                          executableStamp: .distantPast, executable: "Chat")
        }
        var groups = AppStatusConfiguration()
        let member = AppStatusMember(id: "chat", team: "A", position: 0, signals: [.messages])
        groups.bind(member, to: nil)
        runtime.apply(groups)
        runtime.updateApplications([application("A")], running: [])
        runtime.updateUnread(.verifiedCount(10), for: "chat")
        runtime.clear()
        runtime.updateApplications([], running: [])
        runtime.updateApplications([application("A")], running: [])
        runtime.updateUnread(.verifiedCount(10), for: "chat")
        #expect(runtime.presentations[0].unreadSummary?.badge == AggregateSharedBadge.none)
        let original = groups.icons[0].id
        groups.bind(member, to: nil)
        groups.remove(iconID: original)
        runtime.apply(groups)
        #expect(runtime.presentations[0].unreadSummary?.badge == AggregateSharedBadge.none)
        runtime.clear()
        groups.remove(iconID: groups.icons[0].id)
        runtime.apply(groups)
        groups.bind(member, to: nil)
        runtime.apply(groups)
        for count in [11, 5] {
            runtime.updateUnread(.verifiedCount(count), for: "chat")
            #expect(runtime.presentations[0].unreadSummary?.badge == .count(rawTotal: count))
        }
        runtime.clear()
        groups.icons[0].members[0] = .init(id: "chat", team: "B", position: 0, signals: [.messages])
        runtime.apply(groups)
        runtime.updateApplications([application("B")], running: [])
        runtime.updateUnread(.verifiedCount(3), for: "chat")
        #expect(runtime.presentations[0].unreadSummary?.badge == .count(rawTotal: 3))
    }
}
