import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import StatusTrioCore

@Suite("App Status Groups Phase 1 Prototypes (1.2-1.7)")
struct AppStatusGroupsPrototypeTests {

    // MARK: - 1.2 & 1.3 Headless Folding Doubles, Protected Main Icon, Selection & Safety Gate

    @MainActor
    private final class FakeFoldingBackend: MenuBarFoldingBackend {
        var capabilities: MenuBarFoldingMechanismCapabilities
        var externallyHiddenBundleIDs: Set<String>
        var concealedByBackend: Set<String> = []
        var operations: [(bundleID: String, concealed: Bool)] = []
        var shouldFailOperations = false

        init(
            capabilities: MenuBarFoldingMechanismCapabilities,
            externallyHiddenBundleIDs: Set<String> = []
        ) {
            self.capabilities = capabilities
            self.externallyHiddenBundleIDs = externallyHiddenBundleIDs
        }

        func isExternallyHidden(bundleIdentifier: String) -> Bool {
            externallyHiddenBundleIDs.contains(bundleIdentifier)
        }

        func setConcealed(_ concealed: Bool, target: MenuBarControlTargetIdentity) -> Bool {
            guard !shouldFailOperations else { return false }
            operations.append((target.bundleIdentifier, concealed))
            if concealed {
                concealedByBackend.insert(target.bundleIdentifier)
            } else {
                concealedByBackend.remove(target.bundleIdentifier)
            }
            return true
        }
    }

    @Test("1.2 Protected main icon, host dev bundle, and unselected apps are never operated on")
    @MainActor
    func protectedAndUnselectedAppsRemainUntouched() {
        let safeCap = MenuBarFoldingMechanismCapabilities(
            supportsPerAppSelection: true,
            supportsCrashRecoveryWithoutRelaunch: true,
            preservesSystemMenuBarFeatures: true,
            honorsCurrentAppBundleLocation: true,
            requiresAccessibilityPermission: false
        )
        let backend = FakeFoldingBackend(
            capabilities: safeCap,
            externallyHiddenBundleIDs: ["com.other.prehidden"]
        )
        let devBundleID = "com.lingsmbp.StatusTrio.dev.app-status-groups"
        let coordinator = MenuBarFoldingCoordinator(
            hostBundleIdentifier: devBundleID,
            backend: backend
        )
        let icon1 = UUID()
        let live: [MenuBarControlTargetIdentity] = [
            .init(bundleIdentifier: "com.lingsmbp.StatusTrio", teamIdentifier: "TEAM1", processIdentifier: 100, statusItemCount: 2, statusItemIdentifier: nil),
            .init(bundleIdentifier: devBundleID, teamIdentifier: "TEAM1", processIdentifier: 101, statusItemCount: 1, statusItemIdentifier: nil),
            .init(bundleIdentifier: "com.selected.app", teamIdentifier: "TEAMA", processIdentifier: 201, statusItemCount: 1, statusItemIdentifier: nil),
            .init(bundleIdentifier: "com.unselected.app", teamIdentifier: "TEAMB", processIdentifier: 202, statusItemCount: 1, statusItemIdentifier: nil),
            .init(bundleIdentifier: "com.other.prehidden", teamIdentifier: "TEAMC", processIdentifier: 203, statusItemCount: 1, statusItemIdentifier: nil),
        ]

        // Attempt to select main icon, dev bundle, a pre-hidden app, and one valid selected app.
        coordinator.reconcile(
            selectedFoldTargets: [
                "com.lingsmbp.StatusTrio": icon1,
                devBundleID: icon1,
                "com.selected.app": icon1,
                "com.other.prehidden": icon1,
            ],
            expectedTeamIdentifiers: ["com.selected.app": "TEAMA"],
            liveCandidates: live,
            isPermissionGranted: true,
            isMainIconReachableOnScreen: true,
            reachableAggregateIconIDs: [icon1]
        )

        #expect(backend.concealedByBackend == ["com.selected.app"])
        #expect(!backend.operations.contains { $0.bundleID == "com.lingsmbp.StatusTrio" })
        #expect(!backend.operations.contains { $0.bundleID == devBundleID })
        #expect(!backend.operations.contains { $0.bundleID == "com.unselected.app" })
        #expect(!backend.operations.contains { $0.bundleID == "com.other.prehidden" })
        #expect(coordinator.lastBlockReasons["com.lingsmbp.StatusTrio"] == .protectedMainOrHostBundle)
        #expect(coordinator.lastBlockReasons[devBundleID] == .protectedMainOrHostBundle)
    }

    @Test("1.3 macOS 27.3 safety gate disables unsafe mechanisms and tests launch/quit/permission/restart lifecycle")
    @MainActor
    func foldingSafetyGateAndLifecycle() {
        // 1. All three empirically evaluated macOS 27.3 mechanisms fail at least one safety requirement.
        #expect(!MenuBarFoldingMechanismCapabilities.macOS27AssessmentMode(isRunningFromApplicationsFolder: false).isSafeToEnable)
        #expect(!MenuBarFoldingMechanismCapabilities.macOS27AssessmentMode(isRunningFromApplicationsFolder: true).isSafeToEnable)
        #expect(!MenuBarFoldingMechanismCapabilities.controlCenterPlistToggle.isSafeToEnable)
        #expect(!MenuBarFoldingMechanismCapabilities.legacyWidthSpacer.isSafeToEnable)

        // Verify disabled mechanism never touches any target.
        let unsafeBackend = FakeFoldingBackend(
            capabilities: .macOS27AssessmentMode(isRunningFromApplicationsFolder: true)
        )
        let disabledCoordinator = MenuBarFoldingCoordinator(
            hostBundleIdentifier: "com.lingsmbp.StatusTrio.dev.test",
            backend: unsafeBackend
        )
        let iconID = UUID()
        let selectedTarget = MenuBarControlTargetIdentity(
            bundleIdentifier: "io.github.clash-verge-rev.clash-verge-rev",
            teamIdentifier: "CLASH",
            processIdentifier: 1486,
            statusItemCount: 1,
            statusItemIdentifier: nil
        )
        disabledCoordinator.reconcile(
            selectedFoldTargets: [selectedTarget.bundleIdentifier: iconID],
            expectedTeamIdentifiers: [:],
            liveCandidates: [selectedTarget],
            isPermissionGranted: true,
            isMainIconReachableOnScreen: true,
            reachableAggregateIconIDs: [iconID]
        )
        #expect(!disabledCoordinator.isMechanismEnabled)
        #expect(unsafeBackend.operations.isEmpty)
        #expect(disabledCoordinator.lastBlockReasons[selectedTarget.bundleIdentifier] == .mechanismDisabledBySafetyGate)

        // 2. Controlled safe double verifies selected / unselected / pre-hidden across launch, late launch,
        // permission loss, space shortage, service restart (new PID), and normal quit.
        let controlledCap = MenuBarFoldingMechanismCapabilities(
            supportsPerAppSelection: true,
            supportsCrashRecoveryWithoutRelaunch: true,
            preservesSystemMenuBarFeatures: true,
            honorsCurrentAppBundleLocation: true,
            requiresAccessibilityPermission: true
        )
        let backend = FakeFoldingBackend(
            capabilities: controlledCap,
            externallyHiddenBundleIDs: ["com.tool.hidden"]
        )
        let coordinator = MenuBarFoldingCoordinator(
            hostBundleIdentifier: "com.lingsmbp.StatusTrio.dev.test",
            backend: backend
        )
        let appA = MenuBarControlTargetIdentity(bundleIdentifier: "com.app.a", teamIdentifier: "TA", processIdentifier: 301, statusItemCount: 1, statusItemIdentifier: nil)
        let appB = MenuBarControlTargetIdentity(bundleIdentifier: "com.app.b", teamIdentifier: "TB", processIdentifier: 302, statusItemCount: 1, statusItemIdentifier: nil)
        let appC = MenuBarControlTargetIdentity(bundleIdentifier: "com.app.c", teamIdentifier: "TC", processIdentifier: 303, statusItemCount: 1, statusItemIdentifier: nil)
        let hiddenApp = MenuBarControlTargetIdentity(bundleIdentifier: "com.tool.hidden", teamIdentifier: "TH", processIdentifier: 304, statusItemCount: 1, statusItemIdentifier: nil)

        // Launch with only A running; B arrives later; C is unselected; hiddenApp is pre-hidden.
        coordinator.reconcile(
            selectedFoldTargets: ["com.app.a": iconID, "com.app.b": iconID, "com.tool.hidden": iconID],
            expectedTeamIdentifiers: ["com.app.a": "TA", "com.app.b": "TB"],
            liveCandidates: [appA, appC, hiddenApp],
            isPermissionGranted: true,
            isMainIconReachableOnScreen: true,
            reachableAggregateIconIDs: [iconID]
        )
        #expect(backend.concealedByBackend == ["com.app.a"])

        // Late launch of B folds B without re-touching A, C, or hiddenApp.
        coordinator.reconcile(
            selectedFoldTargets: ["com.app.a": iconID, "com.app.b": iconID, "com.tool.hidden": iconID],
            expectedTeamIdentifiers: ["com.app.a": "TA", "com.app.b": "TB"],
            liveCandidates: [appA, appB, appC, hiddenApp],
            isPermissionGranted: true,
            isMainIconReachableOnScreen: true,
            reachableAggregateIconIDs: [iconID]
        )
        #expect(backend.concealedByBackend == ["com.app.a", "com.app.b"])

        // Permission loss releases A and B immediately without touching pre-hidden or unselected apps.
        coordinator.reconcile(
            selectedFoldTargets: ["com.app.a": iconID, "com.app.b": iconID],
            expectedTeamIdentifiers: ["com.app.a": "TA", "com.app.b": "TB"],
            liveCandidates: [appA, appB, appC, hiddenApp],
            isPermissionGranted: false,
            isMainIconReachableOnScreen: true,
            reachableAggregateIconIDs: [iconID]
        )
        #expect(backend.concealedByBackend.isEmpty)
        #expect(coordinator.lastBlockReasons["com.app.a"] == .missingPermission)

        // Service restart / app relaunch with new PID re-acquires cleanly; normal quit releases only live apps.
        let appARestarted = MenuBarControlTargetIdentity(bundleIdentifier: "com.app.a", teamIdentifier: "TA", processIdentifier: 401, statusItemCount: 1, statusItemIdentifier: nil)
        coordinator.reconcile(
            selectedFoldTargets: ["com.app.a": iconID, "com.app.b": iconID],
            expectedTeamIdentifiers: ["com.app.a": "TA", "com.app.b": "TB"],
            liveCandidates: [appARestarted, appB],
            isPermissionGranted: true,
            isMainIconReachableOnScreen: true,
            reachableAggregateIconIDs: [iconID]
        )
        #expect(backend.concealedByBackend == ["com.app.a", "com.app.b"])

        // Suppose B exited before Trio quits: releaseAll restores A and does NOT attempt to wake/unhide terminated B.
        let opsBeforeQuit = backend.operations.count
        coordinator.releaseAll(liveCandidates: [appARestarted])
        let quitOps = Array(backend.operations.dropFirst(opsBeforeQuit))
        #expect(quitOps.count == 1)
        #expect(quitOps.first?.bundleID == "com.app.a")
        #expect(quitOps.first?.concealed == false)
    }

    @Test("4.2 Missing entry space or ambiguous targets never conceal a neighbor")
    @MainActor
    func selectiveEntrySafety() {
        let backend = FakeFoldingBackend(capabilities: .init(
            supportsPerAppSelection: true, supportsCrashRecoveryWithoutRelaunch: true,
            preservesSystemMenuBarFeatures: true, honorsCurrentAppBundleLocation: true,
            requiresAccessibilityPermission: false))
        let coordinator = MenuBarFoldingCoordinator(hostBundleIdentifier: "host", backend: backend)
        let icon = UUID()
        let target = MenuBarControlTargetIdentity(bundleIdentifier: "demo", teamIdentifier: "TEAM",
            processIdentifier: 123, statusItemCount: 1, statusItemIdentifier: nil)
        let different = MenuBarControlTargetIdentity(bundleIdentifier: "demo", teamIdentifier: "OTHER",
            processIdentifier: 456, statusItemCount: 1, statusItemIdentifier: nil)
        func update(_ candidates: [MenuBarControlTargetIdentity], main: Bool = true, reachable: Bool = true) {
            coordinator.reconcile(selectedFoldTargets: ["demo": icon], expectedTeamIdentifiers: ["demo": "TEAM"],
                liveCandidates: candidates, isPermissionGranted: true, isMainIconReachableOnScreen: main,
                reachableAggregateIconIDs: reachable ? [icon] : [])
        }
        update([target], main: false)
        update([target], reachable: false)
        update([different])
        update([target, different])
        #expect(backend.operations.isEmpty)
        update([target])
        #expect(backend.concealedByBackend == ["demo"])
        update([target], reachable: false)
        coordinator.releaseAll(liveCandidates: [target])
        #expect(backend.operations.map(\.concealed) == [true, false])
        #expect(backend.concealedByBackend.isEmpty)
        let snapshot = SystemProtectionActivitySnapshot.verified(sources: [], capturedAtMonotonic: 1)
        let expired = SystemProtectionActivityReader.validated(snapshot, nowMonotonic: 100)
        #expect(!coordinator.evaluateSystemCapsuleFoldingEligibility(activitySnapshot: expired,
            isDetailEntryReachable: true, hasIndependentCapsuleCrashRecovery: true))
        #expect(!coordinator.evaluateSystemCapsuleFoldingEligibility(activitySnapshot: snapshot,
            isDetailEntryReachable: false, hasIndependentCapsuleCrashRecovery: true))
        #expect(!coordinator.evaluateSystemCapsuleFoldingEligibility(activitySnapshot: snapshot,
            isDetailEntryReachable: true, hasIndependentCapsuleCrashRecovery: false))
    }

    // MARK: - 1.4 Original Icon, Native Menu, Submenu Tracking & Ambiguous Fallback

    @Test("1.4 Separates dynamic/static icon, native menu invocation, submenu hold, and safe open-app fallback")
    @MainActor
    func originalMenuAndSubmenuSafety() {
        let clash = MenuBarControlTargetIdentity(
            bundleIdentifier: "io.github.clash-verge-rev.clash-verge-rev",
            teamIdentifier: "CLASH",
            processIdentifier: 1486,
            statusItemCount: 1,
            statusItemIdentifier: nil
        )
        // Static icon fallback + native menu invocation when single item is AX-visible and no Screen Recording grant.
        let staticWithMenu = OriginalAppEntryResolver.resolve(
            bundleIdentifier: clash.bundleIdentifier,
            expectedTeamIdentifier: "CLASH",
            isInstalled: true,
            hasDynamicGlyphWithoutPrompt: false,
            isAccessibilityTrusted: true,
            liveCandidates: [clash],
            isCurrentlyFoldedByTrio: false,
            canTemporarilyRevealSafely: false
        )
        #expect(staticWithMenu == .resolved(iconSource: .staticApplicationIcon, action: .invokeOriginalMenu(target: clash)))

        // Multi-item unnamed target (matching live Status Trio 2-item AX probe) refuses coordinate guessing -> openApplicationOnly.
        let multiItem = MenuBarControlTargetIdentity(
            bundleIdentifier: "com.example.multi",
            teamIdentifier: "TM",
            processIdentifier: 900,
            statusItemCount: 2,
            statusItemIdentifier: nil
        )
        let ambiguous = OriginalAppEntryResolver.resolve(
            bundleIdentifier: "com.example.multi",
            expectedTeamIdentifier: "TM",
            isInstalled: true,
            hasDynamicGlyphWithoutPrompt: true,
            isAccessibilityTrusted: true,
            liveCandidates: [multiItem],
            isCurrentlyFoldedByTrio: false,
            canTemporarilyRevealSafely: false
        )
        if case .resolved(let iconSrc, let action) = ambiguous {
            #expect(iconSrc == .dynamicMenuBarGlyph)
            if case .openApplicationOnly(let bid, _) = action {
                #expect(bid == "com.example.multi")
            } else {
                Issue.record("Expected openApplicationOnly for multi-item unnamed target")
            }
        }

        // Team ID mismatch refuses mis-operating an impostor app.
        let impostor = MenuBarControlTargetIdentity(
            bundleIdentifier: clash.bundleIdentifier,
            teamIdentifier: "DIFFERENT_TEAM",
            processIdentifier: 9999,
            statusItemCount: 1,
            statusItemIdentifier: nil
        )
        let mismatch = OriginalAppEntryResolver.resolve(
            bundleIdentifier: clash.bundleIdentifier,
            expectedTeamIdentifier: "CLASH",
            isInstalled: true,
            hasDynamicGlyphWithoutPrompt: false,
            isAccessibilityTrusted: true,
            liveCandidates: [impostor],
            isCurrentlyFoldedByTrio: false,
            canTemporarilyRevealSafely: false
        )
        if case .resolved(_, let action) = mismatch {
            if case .unavailable = action {} else {
                Issue.record("Expected unavailable when teamIdentifier mismatches")
            }
        }

        // Submenu tracking holds temporary reveal even after Trio's panel closes, and stale generation callbacks are ignored.
        let safeCap = MenuBarFoldingMechanismCapabilities(
            supportsPerAppSelection: true,
            supportsCrashRecoveryWithoutRelaunch: true,
            preservesSystemMenuBarFeatures: true,
            honorsCurrentAppBundleLocation: true,
            requiresAccessibilityPermission: true
        )
        let backend = FakeFoldingBackend(capabilities: safeCap)
        let coordinator = MenuBarFoldingCoordinator(hostBundleIdentifier: "com.lingsmbp.StatusTrio.dev.test", backend: backend)
        let iconID = UUID()
        coordinator.reconcile(
            selectedFoldTargets: [clash.bundleIdentifier: iconID],
            expectedTeamIdentifiers: [clash.bundleIdentifier: "CLASH"],
            liveCandidates: [clash],
            isPermissionGranted: true,
            isMainIconReachableOnScreen: true,
            reachableAggregateIconIDs: [iconID]
        )
        let gen = coordinator.beginTemporaryReveal(bundleIdentifier: clash.bundleIdentifier, isMenuTracking: true)
        #expect(gen != nil)
        // Panel closes while submenu is still tracking -> must NOT re-fold!
        #expect(
            !coordinator.finishTemporaryRevealIfEligible(
                bundleIdentifier: clash.bundleIdentifier,
                generation: gen!,
                stillSelected: true,
                isPermissionGranted: true,
                isAggregateEntryReachable: true
            )
        )
        #expect(!backend.concealedByBackend.contains(clash.bundleIdentifier))

        // Submenu closes, but user unselected folding during reveal -> must stay revealed!
        coordinator.updateMenuTracking(bundleIdentifier: clash.bundleIdentifier, generation: gen!, isMenuTracking: false)
        #expect(
            !coordinator.finishTemporaryRevealIfEligible(
                bundleIdentifier: clash.bundleIdentifier,
                generation: gen!,
                stillSelected: false,
                isPermissionGranted: true,
                isAggregateEntryReachable: true
            )
        )
        #expect(!backend.concealedByBackend.contains(clash.bundleIdentifier))
    }

    // MARK: - 1.5 WeChat & QQ Badge Semantics, Banner Attribution & 16 / 5 / 99+ / Dot Acceptance

    @Test("1.5 Reproduces WeChat & QQ 16, 5, 99+, dot-only, duplicate banner, history exclusion, and restart persistence")
    func weChatAndQQUnreadAcceptance() throws {
        let wechat = "com.tencent.xinWeChat"
        let qq = "com.tencent.qq"
        let icon1 = UUID()
        let icon2 = UUID()

        // Fixture semantics are explicit. A missing value is not zero, and a capped label is not exactly 100.
        #expect(AppDockBadgeSemantics.classify(nil, verifiedUnreadLabel: true) == .unknown(reason: .notObserved))
        #expect(AppDockBadgeSemantics.classify("0", verifiedUnreadLabel: true) == .verifiedCount(0))
        #expect(AppDockBadgeSemantics.classify("10", verifiedUnreadLabel: true) == .verifiedCount(10))
        #expect(AppDockBadgeSemantics.classify("99+", verifiedUnreadLabel: true) == .unreadUnknownCount)
        #expect(AppDockBadgeSemantics.classify("100", verifiedUnreadLabel: true) == .verifiedCount(100))
        #expect(AppDockBadgeSemantics.classify("•", verifiedUnreadLabel: true) == .unreadUnknownCount)
        #expect(AppDockBadgeSemantics.classify("7", verifiedUnreadLabel: false) == .unknown(reason: .unverifiedSemantics))

        var merger = AppUnreadMerger()

        // 1. Duplicate banner callback + verified Dock badge 3 -> counts once, displays "3" (never 4 or 5).
        #expect(merger.ingestBanner(.init(bannerID: "b-1", attributedBundleID: wechat, isFromHistoryList: false, isHistoryOpenBurst: false), iconContainingApp: { _ in icon1 }) == true)
        #expect(merger.ingestBanner(.init(bannerID: "b-1", attributedBundleID: wechat, isFromHistoryList: false, isHistoryOpenBurst: false), iconContainingApp: { _ in icon1 }) == false)
        let afterDup = merger.evaluateIcon(
            iconID: icon1,
            orderedMemberBundleIDs: [wechat],
            unreadEnabledBundleIDs: [wechat],
            baseEvidence: [wechat: .verifiedCount(3)]
        )
        #expect(afterDup.badge == .count(rawTotal: 3))
        #expect(afterDup.badge.formattedText == "3")

        // 2. Notification Center history replay & unattributed banner must not light red dot.
        merger.reconcileEvidence(byBundle: [wechat: .verifiedCount(0)], iconMembers: [icon1: [wechat]])
        #expect(merger.ingestBanner(.init(bannerID: "hist-1", attributedBundleID: wechat, isFromHistoryList: true, isHistoryOpenBurst: false), iconContainingApp: { _ in icon1 }) == false)
        #expect(merger.ingestBanner(.init(bannerID: "unattr-1", attributedBundleID: nil, isFromHistoryList: false, isHistoryOpenBurst: false), iconContainingApp: { _ in icon1 }) == false)
        #expect(
            merger.evaluateIcon(
                iconID: icon1,
                orderedMemberBundleIDs: [wechat],
                unreadEnabledBundleIDs: [wechat],
                baseEvidence: [wechat: .verifiedCount(0)]
            ).badge == .none
        )

        // 3. Acceptance: WeChat 10 + QQ 5 -> Clear whole icon -> Persist & restart -> QQ +1 (becomes 6) -> Displays 16!
        var base: [String: AppUnreadEvidence] = [
            wechat: .verifiedCount(10),
            qq: .verifiedCount(5),
        ]
        #expect(
            merger.evaluateIcon(iconID: icon1, orderedMemberBundleIDs: [wechat, qq], unreadEnabledBundleIDs: [wechat, qq], baseEvidence: base).badge.formattedText == "15"
        )
        merger.clearWholeIcon(iconID: icon1, memberBundleIDs: [wechat, qq], currentBaseEvidence: base)
        #expect(
            merger.evaluateIcon(iconID: icon1, orderedMemberBundleIDs: [wechat, qq], unreadEnabledBundleIDs: [wechat, qq], baseEvidence: base).badge == .none
        )

        // Simulate Trio restart by encoding & decoding persisted local clear state.
        let persistedData = try JSONEncoder().encode(merger.clearState)
        let restoredState = try JSONDecoder().decode(AppUnreadLocalClearState.self, from: persistedData)
        var restartedMerger = AppUnreadMerger(clearState: restoredState)
        restartedMerger.reconcileEvidence(byBundle: base, iconMembers: [icon1: [wechat, qq]])
        #expect(
            restartedMerger.evaluateIcon(iconID: icon1, orderedMemberBundleIDs: [wechat, qq], unreadEnabledBundleIDs: [wechat, qq], baseEvidence: base).badge == .none
        )

        // QQ receives 1 new message (5 -> 6): whole-icon total resumes at 10 + 6 = 16!
        base[qq] = .verifiedCount(6)
        restartedMerger.reconcileEvidence(byBundle: base, iconMembers: [icon1: [wechat, qq]])
        #expect(
            restartedMerger.evaluateIcon(iconID: icon1, orderedMemberBundleIDs: [wechat, qq], unreadEnabledBundleIDs: [wechat, qq], baseEvidence: base).badge.formattedText == "16"
        )

        // 4. Acceptance: Clear at 10 -> user reads down to 4 -> +1 arrives (5) -> Displays 5!
        var dropMerger = AppUnreadMerger()
        dropMerger.clearSingleApp(bundleID: wechat, in: icon1, currentBaseEvidence: .verifiedCount(10))
        dropMerger.reconcileEvidence(byBundle: [wechat: .verifiedCount(4)], iconMembers: [icon1: [wechat]])
        #expect(
            dropMerger.evaluateIcon(iconID: icon1, orderedMemberBundleIDs: [wechat], unreadEnabledBundleIDs: [wechat], baseEvidence: [wechat: .verifiedCount(4)]).badge == .none
        )
        dropMerger.reconcileEvidence(byBundle: [wechat: .verifiedCount(5)], iconMembers: [icon1: [wechat]])
        #expect(
            dropMerger.evaluateIcon(iconID: icon1, orderedMemberBundleIDs: [wechat], unreadEnabledBundleIDs: [wechat], baseEvidence: [wechat: .verifiedCount(5)]).badge.formattedText == "5"
        )

        // 5. Acceptance: WeChat 10 + QQ confirmed unread with unknown count -> pure red dot (never "10");
        // when QQ later reports 5 -> "15"; 99 vs 100 -> "99" vs "99+".
        let mixed = restartedMerger.evaluateIcon(
            iconID: icon1,
            orderedMemberBundleIDs: [wechat, qq],
            unreadEnabledBundleIDs: [wechat, qq],
            baseEvidence: [wechat: .verifiedCount(10), qq: .unreadUnknownCount]
        )
        #expect(mixed.badge == .dot)
        #expect(mixed.badge.formattedText == nil)

        let ninetyNine = restartedMerger.evaluateIcon(
            iconID: icon1,
            orderedMemberBundleIDs: [wechat, qq],
            unreadEnabledBundleIDs: [wechat, qq],
            baseEvidence: [wechat: .verifiedCount(50), qq: .verifiedCount(49)]
        )
        #expect(ninetyNine.badge.formattedText == "99")

        let hundred = restartedMerger.evaluateIcon(
            iconID: icon1,
            orderedMemberBundleIDs: [wechat, qq],
            unreadEnabledBundleIDs: [wechat, qq],
            baseEvidence: [wechat: .verifiedCount(50), qq: .verifiedCount(50)]
        )
        #expect(hundred.badge == .count(rawTotal: 100))
        #expect(hundred.badge.formattedText == "99+")

        // 6. Acceptance: Global clear across icon1 & icon2 -> icon1 replays old banner, icon2 gets fresh uncountable banner -> only icon2 shows dot.
        let otherApp = "com.example.mail"
        var globalMerger = AppUnreadMerger()
        _ = globalMerger.ingestBanner(.init(bannerID: "old-b", attributedBundleID: wechat, isFromHistoryList: false, isHistoryOpenBurst: false), iconContainingApp: { _ in icon1 })
        globalMerger.clearAllIcons(
            icons: [icon1: [wechat], icon2: [otherApp]],
            currentBaseEvidence: [wechat: .verifiedCount(3), otherApp: .unknown(reason: .permissionRequired)]
        )
        _ = globalMerger.ingestBanner(.init(bannerID: "old-b", attributedBundleID: wechat, isFromHistoryList: false, isHistoryOpenBurst: false), iconContainingApp: { _ in icon1 })
        _ = globalMerger.ingestBanner(.init(bannerID: "new-b2", attributedBundleID: otherApp, isFromHistoryList: false, isHistoryOpenBurst: false), iconContainingApp: { _ in icon2 })

        #expect(
            globalMerger.evaluateIcon(iconID: icon1, orderedMemberBundleIDs: [wechat], unreadEnabledBundleIDs: [wechat], baseEvidence: [wechat: .verifiedCount(3)]).badge == .none
        )
        #expect(
            globalMerger.evaluateIcon(iconID: icon2, orderedMemberBundleIDs: [otherApp], unreadEnabledBundleIDs: [otherApp], baseEvidence: [otherApp: .unknown(reason: .permissionRequired)]).badge == .dot
        )
    }

    // MARK: - 1.6 macOS 27.3 System Protection Activity Deduplication & Live Probe Compatibility

    @Test("1.6 Counts 3 active sources when Filee accesses 3 resources, excludes recent usage & targets, and protects capsule")
    func systemProtectionActivityDeduplicationAndFallback() {
        let bootUUID = "BOOT-27-3-TEST"
        let now: TimeInterval = 131_750.0
        let dict: [String: Any] = [
            "version": 1,
            "session": ["bootSessionUUID": bootUUID, "auditSessionID": 100001],
            "clients": [
                [
                    "client": [
                        "identityKey": "bundle:com.sogou.voiceassistant",
                        "responsibleIdentityKey": "bundle:com.sogou.voiceassistant",
                        "displayName": "搜狗语音输入法",
                        "platformBinary": false,
                    ],
                    "activities": [],
                    "taps": [["identifier": 1, "lastAssertedTime": now - 0.5]],
                ],
                // Filee accessing 3 resources across two client sessions + multiple activities/taps -> must count as 1!
                [
                    "client": [
                        "identityKey": "bundle:com.filee.app.helper",
                        "responsibleIdentityKey": "bundle:com.filee.app",
                        "displayName": "Filee",
                        "platformBinary": false,
                    ],
                    "activities": [
                        ["kind": 0, "targets": ["bundle:com.apple.finder"], "allApps": false],
                        ["kind": 1, "targets": ["bundle:com.tencent.xinWeChat"], "allApps": false],
                    ],
                    "lastTimedActivityTime": now - 1.0,
                    "taps": [["identifier": 2, "lastAssertedTime": now - 0.2]],
                ],
                [
                    "client": [
                        "identityKey": "bundle:com.filee.app",
                        "responsibleIdentityKey": "bundle:com.filee.app",
                        "displayName": "Filee",
                        "platformBinary": false,
                    ],
                    "activities": [],
                    "taps": [["identifier": 3, "lastAssertedTime": now - 0.3]],
                ],
                [
                    "client": [
                        "identityKey": "bundle:com.Ebullioscopic.Atoll",
                        "responsibleIdentityKey": "bundle:com.Ebullioscopic.Atoll",
                        "displayName": "Atoll",
                        "platformBinary": false,
                    ],
                    "activities": [["kind": 0, "targets": ["bundle:com.apple.Music"], "allApps": false]],
                    "lastTimedActivityTime": now - 0.8,
                    "taps": [["identifier": 4, "lastAssertedTime": now - 0.1]],
                ],
                // Authorized but currently idle client (empty activities & stale tap) -> excluded!
                [
                    "client": [
                        "identityKey": "bundle:com.idle.tool",
                        "responsibleIdentityKey": "bundle:com.idle.tool",
                        "displayName": "IdleTool",
                        "platformBinary": false,
                    ],
                    "activities": [],
                    "taps": [["identifier": 5, "lastAssertedTime": now - 3600]],
                ],
            ],
            // Recent historical usage & accessed targets -> MUST BE EXCLUDED!
            "usage": [
                [
                    "source": ["identityKey": "bundle:com.recent.historical", "displayName": "HistoricalApp"],
                    "target": ["identityKey": "bundle:com.accessed.victim", "displayName": "VictimApp"],
                    "usage": ["firstUsageTime": now - 500, "lastUsageTime": now - 300],
                ],
            ],
        ]

        let snapshot = SystemProtectionActivityReader.parseDisplayInUseStateDictionary(
            dict,
            expectedBootSessionUUID: bootUUID,
            nowMonotonic: now
        )
        #expect(snapshot.verifiedCount == 3)
        let names = snapshot.verifiedSources?.map { $0.displayName } ?? []
        #expect(names == ["搜狗语音输入法", "Filee", "Atoll"])
        let filee = snapshot.verifiedSources?.first { $0.bundleIdentifier == "com.filee.app" }
        #expect(filee?.accessKinds == [.accessibilityActivity, .eventTap])

        // Foreign boot session or expired snapshot falls back to .unavailable (never 0!).
        let mismatch = SystemProtectionActivityReader.parseDisplayInUseStateDictionary(
            dict,
            expectedBootSessionUUID: "DIFFERENT-BOOT",
            nowMonotonic: now
        )
        #expect(mismatch == .unavailable(reason: .bootSessionMismatch))
        #expect(mismatch.verifiedCount == nil)

        let expired = SystemProtectionActivityReader.validated(snapshot, nowMonotonic: now + 120, ttl: 30)
        #expect(expired == .unavailable(reason: .snapshotExpired))
        #expect(expired.verifiedCount == nil)

        // Verified 0 active sources: empty `clients` or only idle / platformBinary clients must report `.verified([])` (0), never `.unavailable`.
        let zeroEmptyClients = SystemProtectionActivityReader.parseDisplayInUseStateDictionary(
            [
                "version": 1,
                "session": ["bootSessionUUID": bootUUID],
                "clients": [[String: Any]](),
            ],
            expectedBootSessionUUID: bootUUID,
            nowMonotonic: now
        )
        #expect(zeroEmptyClients.verifiedCount == 0)
        #expect(AggregateIconSceneState.bottomVisual(from: zeroEmptyClients, enabled: true) == .activeSources(activeCount: 0, isSaturated: false))

        let zeroAllIdleOrPlatform = SystemProtectionActivityReader.parseDisplayInUseStateDictionary(
            [
                "version": 1,
                "session": ["bootSessionUUID": bootUUID],
                "clients": [
                    [
                        "client": ["identityKey": "bundle:com.apple.controlcenter", "platformBinary": true],
                        "activities": [],
                        "taps": [["identifier": 1, "lastAssertedTime": now]],
                    ],
                    [
                        "client": ["identityKey": "bundle:com.idle.only", "displayName": "IdleOnly", "platformBinary": false],
                        "activities": [],
                        "lastTimedActivityTime": now - 1800,
                        "taps": [["identifier": 2, "lastAssertedTime": now - 1800]],
                    ],
                ],
            ],
            expectedBootSessionUUID: bootUUID,
            nowMonotonic: now
        )
        #expect(zeroAllIdleOrPlatform.verifiedCount == 0)

        // Untimed active `activities` entry (no `lastTimedActivityTime` key) + integer plist timestamps + idle neighbor -> verified 1 active source.
        let untimedAndIdle = SystemProtectionActivityReader.parseDisplayInUseStateDictionary(
            [
                "version": 1,
                "session": ["bootSessionUUID": bootUUID],
                "clients": [
                    [
                        "client": ["identityKey": "bundle:com.untimed.ax", "displayName": "UntimedAX", "platformBinary": false],
                        "addedTime": Int(now - 10),
                        "activities": [["kind": 0, "targets": ["bundle:com.apple.finder"], "allApps": false]],
                        "taps": [[String: Any]](),
                    ],
                    [
                        "client": ["identityKey": "bundle:com.idle.neighbor", "displayName": "IdleNeighbor", "platformBinary": false],
                        "activities": [[String: Any]](),
                        "taps": [["identifier": 9, "lastAssertedTime": Int(now - 900)]],
                    ],
                ],
            ],
            expectedBootSessionUUID: bootUUID,
            nowMonotonic: now
        )
        #expect(untimedAndIdle.verifiedCount == 1)
        #expect(untimedAndIdle.verifiedSources?.first?.displayName == "UntimedAX")

        // Corrupted boolean/string timestamp rejects malformed state instead of guessing.
        let malformedTap = SystemProtectionActivityReader.parseDisplayInUseStateDictionary(
            [
                "version": 1,
                "session": ["bootSessionUUID": bootUUID],
                "clients": [
                    [
                        "client": ["identityKey": "bundle:com.bad.tap", "platformBinary": false],
                        "activities": [[String: Any]](),
                        "taps": [["identifier": 1, "lastAssertedTime": true]],
                    ],
                ],
            ],
            expectedBootSessionUUID: bootUUID,
            nowMonotonic: now
        )
        #expect(malformedTap == .unavailable(reason: .malformedState))
    }

    // MARK: - 1.7 Real Menu-Bar Size Readability Matrix (0-6 Points, 99+, Dot, Light/Dark/High-Contrast)

    @Test("1.7 Renders 0-6 points, center ?, fold glyph, bottom arc, dot and 99+ across 18/22/24pt and appearances without clipping")
    func realMenuBarSizeReadabilityMatrix() throws {
        let appearances: [(String, AggregateIconAppearanceContext)] = [
            ("light", .light),
            ("dark", .dark),
            ("lightHC", .lightHighContrast),
            ("darkHC", .darkHighContrast),
        ]
        let sizes: [(CGFloat, CGFloat)] = [
            (18, 1),
            (18, 2),
            (22, 2),
            (24, 2),
        ]
        let badges: [AggregateSharedBadge] = [
            .none,
            .dot,
            .count(rawTotal: 15),
            .count(rawTotal: 120), // "99+"
        ]
        let palette = [
            AggregateBuiltInPalette.errorRed,
            AggregateBuiltInPalette.idleBlue,
            AggregateBuiltInPalette.activeGreen,
            AggregateBuiltInPalette.tunPurple,
            AggregateBuiltInPalette.inProgressYellow,
            AggregateBuiltInPalette.actionRequiredOrange,
        ]

        for (_, appearance) in appearances {
            for (ptSize, scale) in sizes {
                for pointCount in 0...6 {
                    for badge in badges {
                        let points: [AggregateOuterPointVisual] = (0..<pointCount).map { idx in
                            idx == pointCount - 1 && pointCount == 6
                                ? .unknownHollow
                                : .filled(color: palette[idx % palette.count])
                        }
                        let center: AggregateCenterVisual = pointCount == 0
                            ? .foldOnlyContainerGlyph
                            : (pointCount == 1 ? .unknownQuestionMark : .statusDisc(color: AggregateBuiltInPalette.tunPurple, symbolName: nil))
                        let bottom: AggregateBottomActivityVisual = pointCount % 2 == 0
                            ? .activeSources(activeCount: 8, isSaturated: false)
                            : .activeSources(activeCount: 3, isSaturated: false)
                        let scene = AggregateIconSceneState(
                            pointCount: pointCount,
                            points: points,
                            center: center,
                            bottomActivity: bottom,
                            badge: badge
                        )
                        let image = try #require(
                            AggregateIconRenderer.renderMenuBarCGImage(
                                scene: scene,
                                iconPointHeight: ptSize,
                                scale: scale,
                                appearance: appearance
                            )
                        )
                        #expect(image.height == Int((ptSize * scale).rounded(.up)))

                        let metrics = try inspectBitmap(image)
                        #expect(metrics.visiblePixels > 0)
                        // Verify no clipping against top, bottom, left, or right outer pixel border!
                        #expect(metrics.borderSolidPixels == 0, "Clipped at size=\(ptSize)@\(scale)x count=\(pointCount) badge=\(badge)")
                    }
                }
            }
        }
    }

    private struct BitmapInspection {
        let visiblePixels: Int
        let borderSolidPixels: Int
    }

    private func inspectBitmap(_ cgImage: CGImage) throws -> BitmapInspection {
        let w = cgImage.width
        let h = cgImage.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = try #require(
            CGContext(
                data: &bytes,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: w * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        )
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))

        var visible = 0
        var borderSolid = 0
        for y in 0..<h {
            for x in 0..<w {
                let a = bytes[(y * w + x) * 4 + 3]
                if a > 16 {
                    visible += 1
                }
                if (x == 0 || x == w - 1 || y == 0 || y == h - 1) && a > 180 {
                    borderSolid += 1
                }
            }
        }
        return BitmapInspection(visiblePixels: visible, borderSolidPixels: borderSolid)
    }
}
