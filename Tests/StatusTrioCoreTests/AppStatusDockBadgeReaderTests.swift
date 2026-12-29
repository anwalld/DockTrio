import ApplicationServices
import Foundation
import os
import Testing
@testable import StatusTrioCore

struct AppStatusDockBadgeReaderTests {
    private typealias Reader = AppStatusDockBadgeReader

    @Test func onlyExactSelectedFileURLsMatch() {
        let app = URL(fileURLWithPath: "/Applications/Selected.app")
        let selected = ["id": app]
        #expect(Reader.matchingID(app, targets: selected) == "id")
        #expect(Reader.matchingID(app, targets: [:]) == nil)
        #expect(Reader.matchingID(app, targets: ["id": app, "other": app]) == nil)
        for url in [URL(fileURLWithPath: "/tmp/Selected.app"), app.appendingPathComponent("Contents"),
                    URL(fileURLWithPath: "/Applications/selected.app"),
                    URL(string: "https://example.org/Applications/Selected.app")!] {
            #expect(Reader.matchingID(url, targets: selected) == nil)
        }
    }

    @Test func strictDockLabelAndAXFailures() {
        #expect(Reader.evidence(status: .apiDisabled, label: "8") == .unknown(reason: .permissionRequired))
        #expect(Reader.evidence(status: .cannotComplete, label: "8") == .unknown(reason: .notObserved))
        #expect(Reader.evidence(status: .attributeUnsupported, label: nil) == .unknown(reason: .notObserved))
        #expect(Reader.evidence(status: .success, label: nil) == .unknown(reason: .notObserved))
        #expect(Reader.evidence(status: .noValue, label: nil) == .verifiedCount(0))
        #expect(Reader.evidence(status: .success, label: "") == .verifiedCount(0))
        #expect(Reader.evidence(status: .success, label: "013") == .verifiedCount(13))
        for label in ["•", "99+", String(Int.max) + "0"] {
            #expect(Reader.evidence(status: .success, label: label) == .unreadUnknownCount)
        }
        for label in ["+2", "-1", "-0", " 2", "2 ", "2+", "!", "1,000", "12 messages"] {
            #expect(Reader.evidence(status: .success, label: label) == .unknown(reason: .unverifiedSemantics))
        }
    }

    @Test func sumOverflowDoesNotClaimExactCount() {
        let summary = AppUnreadMerger().evaluateIcon(iconID: UUID(), orderedMemberBundleIDs: ["a", "b"],
            unreadEnabledBundleIDs: ["a", "b"], baseEvidence: ["a": .verifiedCount(.max), "b": .verifiedCount(1)])
        #expect(summary.badge == .dot)
        #expect(summary.memberDetails.first?.evidence == .verifiedCount(.max))
    }

    @MainActor @Test(.timeLimit(.minutes(1))) func demandChangesCancelLateReadsAndRestartDeduplication() async throws {
        let samples = OSAllocatedUnfairLock(initialState: 0)
        // Synchronize on actual reader and delivery events. Concurrent rendering
        // tests can keep MainActor busy across multiple polling intervals.
        let events = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let releaseOldRead = DispatchSemaphore(value: 0)
        let monitor = AppStatusDockBadgeMonitor(interval: .milliseconds(20)) { targets, _ in
            samples.withLock { $0 += 1 }
            events.continuation.yield(())
            if targets["old"] != nil {
                // Only the background reader waits. The main actor switches targets first.
                let outcome = releaseOldRead.wait(timeout: .now() + 10)
                #expect(outcome == .success)
            }
            return targets.mapValues { _ in .verifiedCount(5) }
        }
        defer {
            events.continuation.finish()
            monitor.stop()
            releaseOldRead.signal()
        }
        var delivered: [[String: AppUnreadEvidence]] = []
        @MainActor func waitUntil(_ ready: @MainActor () -> Bool) async throws {
            if ready() { return }
            for await _ in events.stream {
                if ready() { return }
            }
            try #require(ready())
        }
        let receive: @MainActor ([String: AppUnreadEvidence]) -> Void = { result in
            delivered.append(result)
            events.continuation.yield(())
        }
        let current = ["new": URL(fileURLWithPath: "/Applications/New.app")]
        monitor.reconcile([:], deliver: receive)
        #expect(samples.withLock { $0 } == 0)
        monitor.reconcile(["old": URL(fileURLWithPath: "/Applications/Old.app")], deliver: receive)
        try await waitUntil { samples.withLock { $0 } > 0 }
        monitor.reconcile(current, deliver: receive)
        releaseOldRead.signal()
        try await waitUntil { samples.withLock { $0 } >= 4 && !delivered.isEmpty }
        #expect(delivered == [["new": .verifiedCount(5)]])
        monitor.reconcile([:], deliver: receive)
        let stopped = samples.withLock { $0 }
        try await Task.sleep(for: .milliseconds(80))
        #expect(samples.withLock { $0 } == stopped)
        monitor.reconcile(current, deliver: receive)
        try await waitUntil { delivered.count == 2 }
        #expect(delivered.first == delivered.last)
    }
}
