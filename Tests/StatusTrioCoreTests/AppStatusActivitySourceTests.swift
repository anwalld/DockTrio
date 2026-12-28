import Combine
import Foundation
import Testing
@testable import StatusTrioCore

struct AppStatusActivitySourceTests {
    @Test func processMetadataSkipsInactiveAndPreservesPositiveEvidence() {
        var requested: [UInt32] = []
        let flags: [UInt32: UInt32] = [1: 0, 2: 1, 3: 1, 4: 2]
        let ids = ActiveAudioInputs.activeBundles(processes: [1, 2, 3, 4, 5], running: {
            flags[$0]
        }, identifier: { process in
            requested.append(process)
            return " org.example.voice "
        })
        #expect(requested == [2, 3])
        #expect(ids == ["org.example.voice"])
        let missing = ActiveAudioInputs.activeBundles(processes: [1], running: { _ in 1 }, identifier: { _ in nil })
        #expect(missing == nil)
        let idle = ActiveAudioInputs.activeBundles(processes: [1], running: { _ in 0 }, identifier: { _ in nil })
        #expect(idle == [])
    }

    @Test func mergesResponsibleIdentityAndUnionsPermissions() throws {
        let table: [String: Any] = [
            "session": ["bootSessionUUID": "boot"],
            "clients": [
                ["client": ["identityKey": "bundle:org.example.helper",
                            "responsibleIdentityKey": "bundle:org.example.Voice", "displayName": "Voice"],
                 "activities": [["kind": "live"]], "taps": []],
                ["client": ["identityKey": "org.example.voice"], "activities": [], "taps": [["lastAssertedTime": 98]]]
            ] as [[String: Any]]
        ]
        let display = SystemProtectionActivityReader.parseDisplayInUseStateDictionary(
            table, expectedBootSessionUUID: "boot", nowMonotonic: 100)
        let result = SystemProtectionActivityReader.mergingInputs(display,
            bundles: ["org.example.voice", "org.example.calls", "org.example.Calls"], now: 101)
        let sources = try #require(result.verifiedSources)
        #expect(sources.count == 2)
        #expect(sources.first?.displayName == "Voice")
        #expect(sources.first?.accessKinds == [.eventTap, .accessibilityActivity, .microphone])
        #expect(sources.last?.accessKinds == [.microphone])
        #expect(SystemProtectionActivityReader.validated(result, nowMonotonic: 131).verifiedCount == nil)
    }

    @Test func missingProviderNeverFabricatesZero() {
        let missing = SystemProtectionActivitySnapshot.unavailable(reason: .unsupportedOrMissingState)
        let empty = SystemProtectionActivitySnapshot.verified(sources: [], capturedAtMonotonic: 100)
        #expect(SystemProtectionActivityReader.mergingInputs(missing, bundles: [], now: 100) == missing)
        #expect(SystemProtectionActivityReader.mergingInputs(missing, bundles: nil, now: 100) == missing)
        #expect(SystemProtectionActivityReader.mergingInputs(empty, bundles: nil, now: 100).verifiedCount == nil)
        #expect(SystemProtectionActivityReader.mergingInputs(empty, bundles: [], now: 100).verifiedCount == 0)
        let audio = SystemProtectionActivityReader.mergingInputs(missing, bundles: ["org.example.voice"], now: 100)
        #expect(audio.verifiedCount == 1)
        #expect(audio.verifiedSources?.first?.accessKinds == [.microphone])
    }

    @MainActor
    @Test func unreadFootersReuseEvidenceWithoutOtherSubscriptions() throws {
        let suite = "AppStatusActivity.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsStore(defaults: defaults, systemChargeLimit: { nil })
        let runtime = AppStatusRuntime(defaults: defaults, supportsActivitySnapshot: {
            Issue.record("Unread footer requested protection activity")
            return false
        })
        defer { runtime.stop() }
        let metrics = PassthroughSubject<StatusSnapshot, Never>().handleEvents(receiveSubscription: { _ in
            Issue.record("Unread footer subscribed to battery or volume")
        })
        runtime.bind(to: store, snapshots: metrics.eraseToAnyPublisher())
        let app = DiscoveredApp(id: "org.example.chat", name: "Chat", url: URL(fileURLWithPath: "/Examples/Chat.app"),
            team: "TEAM", version: "1", stamp: .distantPast, metadataStamp: .distantPast,
            executableStamp: .distantPast, executable: "Chat")
        runtime.updateApplications([app], running: [])
        var member = AppStatusMember(id: app.id, team: app.team, position: 0)
        #expect(AppStatusRuntime.badgeApplications(members: [member], apps: [app]).isEmpty)
        member.signals = [.messages]
        #expect(AppStatusRuntime.badgeApplications(members: [member], apps: [app]) == [app.id: app])
        let otherTeam = AppStatusMember(id: app.id, team: "OTHER", position: 0, signals: [.messages])
        #expect(AppStatusRuntime.badgeApplications(members: [otherTeam], apps: [app]).isEmpty)
        member.position = nil
        #expect(AppStatusRuntime.badgeApplications(members: [member], apps: [app]).isEmpty)
        var groups = AppStatusConfiguration()
        groups.bind(.init(id: app.id, team: app.team, position: 0), to: nil)
        groups.icons[0].members[0].signals = [.messages]
        for source in [AppStatusBottomSource.unreadDots, .unreadLength] {
            groups.icons[0].bottomSource = source
            store.setAppStatusGroups(groups)
            runtime.updateUnread(.verifiedCount(7), for: app.id)
            let presentation = try #require(runtime.presentations.first)
            #expect(presentation.icon.bottomSource == source)
            #expect(presentation.unreadSummary?.badge == .count(rawTotal: 7))
        }
    }
}
