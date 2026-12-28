import Foundation

/// Identifies a menu-bar target candidate with verified process/bundle provenance.
struct MenuBarControlTargetIdentity: Codable, Equatable, Hashable, Sendable {
    let bundleIdentifier: String
    let teamIdentifier: String?
    let processIdentifier: Int32
    /// Number of status items exposed by this process on `AXExtrasMenuBar`.
    let statusItemCount: Int
    /// Optional stable AXIdentifier when a multi-item app exposes one.
    let statusItemIdentifier: String?
}

/// Capabilities of a menu-bar folding mechanism verified for a specific OS + environment combination.
struct MenuBarFoldingMechanismCapabilities: Equatable, Sendable {
    /// Can hide only selected targets without sweeping unselected neighbors (`只能整体折叠` -> false).
    let supportsPerAppSelection: Bool
    /// Automatically restores original entries if Trio crashes or receives `SIGKILL`, without restarting Trio.
    let supportsCrashRecoveryWithoutRelaunch: Bool
    /// Leaves system Clock -> Notification Center, Focus, Now Playing, and Protection Capsule untouched.
    let preservesSystemMenuBarFeatures: Bool
    /// Honors allowlist for the running Trio bundle path (e.g. `/Applications` vs isolated `dist/` dev bundle).
    let honorsCurrentAppBundleLocation: Bool
    /// Requires Accessibility permission to operate.
    let requiresAccessibilityPermission: Bool

    var isSafeToEnable: Bool {
        supportsPerAppSelection
            && supportsCrashRecoveryWithoutRelaunch
            && preservesSystemMenuBarFeatures
            && honorsCurrentAppBundleLocation
    }

    /// Documented empirical capability assessment for macOS 27.3 (`26C91`) `MBAssessmentModeAssertion`.
    static func macOS27AssessmentMode(isRunningFromApplicationsFolder: Bool) -> Self {
        Self(
            supportsPerAppSelection: true,
            supportsCrashRecoveryWithoutRelaunch: true,
            // Verified failure on macOS 27.0-27.3: conceals Focus, Now Playing, camera indicator,
            // and blocks Clock from opening Notification Center.
            preservesSystemMenuBarFeatures: false,
            honorsCurrentAppBundleLocation: isRunningFromApplicationsFolder,
            requiresAccessibilityPermission: false
        )
    }

    /// Documented empirical capability assessment for Control Center `Allow in Menu Bar` plist mutation.
    static let controlCenterPlistToggle = Self(
        supportsPerAppSelection: true,
        // Persisted plist edits survive SIGKILL until Trio relaunches.
        supportsCrashRecoveryWithoutRelaunch: false,
        preservesSystemMenuBarFeatures: true,
        honorsCurrentAppBundleLocation: true,
        requiresAccessibilityPermission: false
    )

    /// Documented empirical capability assessment for legacy width spacer / divider folding.
    static let legacyWidthSpacer = Self(
        // Folds an entire side of the bar rather than selected targets only.
        supportsPerAppSelection: false,
        supportsCrashRecoveryWithoutRelaunch: true,
        preservesSystemMenuBarFeatures: true,
        honorsCurrentAppBundleLocation: true,
        requiresAccessibilityPermission: false
    )
}

/// Reasons a folding request was refused or released back to its original menu-bar entry.
enum MenuBarFoldingBlockReason: String, Codable, Equatable, Hashable, Sendable {
    case protectedMainOrHostBundle
    case notSelectedByUser
    case mechanismDisabledBySafetyGate
    case ambiguousOrMismatchedIdentity
    case missingPermission
    case mainOrAggregateEntryUnreachable
    case systemCapsuleProtectionActive
    case backendOperationFailed
}

/// Lifecycle state of one controlled third-party menu-bar entry (`design.md` §6).
enum MenuBarFoldedItemState: Equatable, Sendable {
    case untouched
    case folded(generation: Int, target: MenuBarControlTargetIdentity)
    case temporarilyRevealed(generation: Int, target: MenuBarControlTargetIdentity, isMenuTracking: Bool)
}

/// Backend double / adapter boundary for menu-bar visibility control.
@MainActor
protocol MenuBarFoldingBackend: AnyObject {
    var capabilities: MenuBarFoldingMechanismCapabilities { get }
    /// Returns currently visible third-party bundle IDs and any pre-existing external hidden set.
    func isExternallyHidden(bundleIdentifier: String) -> Bool
    func setConcealed(_ concealed: Bool, target: MenuBarControlTargetIdentity) -> Bool
}

/// Coordinates selective folding, temporary reveal, release, and crash/wake reconciliation.
///
/// Enforces Trio's non-negotiable invariants:
/// 1. Never touches `com.lingsmbp.StatusTrio` or the running dev bundle's own main icon.
/// 2. Never touches unselected apps or apps hidden by another tool prior to Trio's takeover.
/// 3. Refuses to fold whenever `capabilities.isSafeToEnable` is `false` (default on macOS 27.3),
///    when main or aggregate entry is unreachable due to menu-bar space exhaustion, or when
///    target identity is ambiguous (e.g. duplicate name / mismatched team ID).
@MainActor
final class MenuBarFoldingCoordinator {
    static let productionMainBundleID = "com.lingsmbp.StatusTrio"

    private let hostBundleIdentifier: String
    private let backend: any MenuBarFoldingBackend
    private(set) var states: [String: MenuBarFoldedItemState] = [:]
    private(set) var lastBlockReasons: [String: MenuBarFoldingBlockReason] = [:]
    private(set) var generationCounter: Int = 0
    private(set) var isSystemCapsuleFoldingAllowed = false

    init(
        hostBundleIdentifier: String,
        backend: any MenuBarFoldingBackend
    ) {
        self.hostBundleIdentifier = hostBundleIdentifier
        self.backend = backend
    }

    var isMechanismEnabled: Bool {
        backend.capabilities.isSafeToEnable
    }

    func isProtectedBundle(_ bundleIdentifier: String) -> Bool {
        bundleIdentifier == Self.productionMainBundleID || bundleIdentifier == hostBundleIdentifier
    }

    /// Evaluates and applies folding for user-selected targets while leaving unselected and
    /// externally pre-hidden targets untouched.
    func reconcile(
        selectedFoldTargets: [String: UUID],
        expectedTeamIdentifiers: [String: String],
        liveCandidates: [MenuBarControlTargetIdentity],
        isPermissionGranted: Bool,
        isMainIconReachableOnScreen: Bool,
        reachableAggregateIconIDs: Set<UUID>
    ) {
        // First release any currently owned targets that lost selection, reachability, permission, or mechanism safety.
        for bundleID in Array(states.keys).sorted() {
            guard states[bundleID] != nil, states[bundleID] != .untouched else { continue }
            guard backend.capabilities.isSafeToEnable else {
                releaseTarget(bundleIdentifier: bundleID, liveCandidates: liveCandidates, reason: .mechanismDisabledBySafetyGate)
                continue
            }
            if backend.capabilities.requiresAccessibilityPermission && !isPermissionGranted {
                releaseTarget(bundleIdentifier: bundleID, liveCandidates: liveCandidates, reason: .missingPermission)
                continue
            }
            guard let owningIconID = selectedFoldTargets[bundleID] else {
                releaseTarget(bundleIdentifier: bundleID, liveCandidates: liveCandidates, reason: .notSelectedByUser)
                continue
            }
            guard isMainIconReachableOnScreen, reachableAggregateIconIDs.contains(owningIconID) else {
                releaseTarget(bundleIdentifier: bundleID, liveCandidates: liveCandidates, reason: .mainOrAggregateEntryUnreachable)
                continue
            }
        }

        // Next evaluate selected targets.
        for (bundleID, owningIconID) in selectedFoldTargets.sorted(by: { $0.key < $1.key }) {
            if isProtectedBundle(bundleID) {
                lastBlockReasons[bundleID] = .protectedMainOrHostBundle
                continue
            }
            guard backend.capabilities.isSafeToEnable else {
                lastBlockReasons[bundleID] = .mechanismDisabledBySafetyGate
                continue
            }
            if backend.capabilities.requiresAccessibilityPermission && !isPermissionGranted {
                lastBlockReasons[bundleID] = .missingPermission
                continue
            }
            guard isMainIconReachableOnScreen, reachableAggregateIconIDs.contains(owningIconID) else {
                lastBlockReasons[bundleID] = .mainOrAggregateEntryUnreachable
                continue
            }
            let matching = liveCandidates.filter { $0.bundleIdentifier == bundleID }
            guard matching.count == 1, let candidate = matching.first,
                  candidate.statusItemCount == 1, candidate.processIdentifier > 0 else {
                releaseTarget(bundleIdentifier: bundleID, liveCandidates: liveCandidates, reason: .ambiguousOrMismatchedIdentity)
                // Zero (not running yet) or >1 same-bundle/ambiguous processes.
                if matching.count > 1 {
                    lastBlockReasons[bundleID] = .ambiguousOrMismatchedIdentity
                }
                continue
            }
            if let expectedTeam = expectedTeamIdentifiers[bundleID],
               expectedTeam != candidate.teamIdentifier {
                lastBlockReasons[bundleID] = .ambiguousOrMismatchedIdentity
                if states[bundleID] != nil && states[bundleID] != .untouched {
                    releaseTarget(bundleIdentifier: bundleID, liveCandidates: liveCandidates, reason: .ambiguousOrMismatchedIdentity)
                }
                continue
            }
            // Never claim ownership over an entry already hidden by the user or another tool.
            if states[bundleID] == nil || states[bundleID] == .untouched {
                if backend.isExternallyHidden(bundleIdentifier: bundleID) {
                    continue
                }
            }
            if case .temporarilyRevealed = states[bundleID] {
                continue
            }
            if case .folded(_, let existingTarget) = states[bundleID], existingTarget == candidate {
                continue
            }

            generationCounter += 1
            let gen = generationCounter
            if backend.setConcealed(true, target: candidate) {
                states[bundleID] = .folded(generation: gen, target: candidate)
                lastBlockReasons.removeValue(forKey: bundleID)
            } else {
                states[bundleID] = .untouched
                lastBlockReasons[bundleID] = .backendOperationFailed
            }
        }
    }

    /// Temporarily reveals a folded item (e.g. while operating its original menu/submenus).
    /// Returns the generation token required when ending the temporary reveal.
    func beginTemporaryReveal(bundleIdentifier: String, isMenuTracking: Bool) -> Int? {
        guard case .folded(let gen, let target) = states[bundleIdentifier] else { return nil }
        guard backend.setConcealed(false, target: target) else { return nil }
        states[bundleIdentifier] = .temporarilyRevealed(
            generation: gen,
            target: target,
            isMenuTracking: isMenuTracking
        )
        return gen
    }

    /// Updates submenu / menu tracking state. Closing Trio's panel while `isMenuTracking == true`
    /// MUST NOT prematurely re-fold the item.
    func updateMenuTracking(bundleIdentifier: String, generation: Int, isMenuTracking: Bool) {
        guard case .temporarilyRevealed(let currentGen, let target, _) = states[bundleIdentifier],
              currentGen == generation else { return }
        states[bundleIdentifier] = .temporarilyRevealed(
            generation: currentGen,
            target: target,
            isMenuTracking: isMenuTracking
        )
    }

    /// Completes a temporary reveal only if generation, selection, permissions, and reachability
    /// still match and native menu tracking has ended. Stale callbacks are ignored safely.
    @discardableResult
    func finishTemporaryRevealIfEligible(
        bundleIdentifier: String,
        generation: Int,
        stillSelected: Bool,
        isPermissionGranted: Bool,
        isAggregateEntryReachable: Bool
    ) -> Bool {
        guard case .temporarilyRevealed(let currentGen, let target, let isMenuTracking) = states[bundleIdentifier],
              currentGen == generation else {
            return false
        }
        guard !isMenuTracking else {
            // Submenu is still open — refuse to fold early!
            return false
        }
        guard stillSelected,
              backend.capabilities.isSafeToEnable,
              (!backend.capabilities.requiresAccessibilityPermission || isPermissionGranted),
              isAggregateEntryReachable else {
            states[bundleIdentifier] = .untouched
            return false
        }
        if backend.setConcealed(true, target: target) {
            states[bundleIdentifier] = .folded(generation: currentGen, target: target)
            return true
        }
        states[bundleIdentifier] = .untouched
        return false
    }

    /// Idempotently releases Trio's own folding effect on one app without launching terminated apps
    /// or overwriting other tools' choices.
    func releaseTarget(
        bundleIdentifier: String,
        liveCandidates: [MenuBarControlTargetIdentity],
        reason: MenuBarFoldingBlockReason? = nil
    ) {
        defer {
            states[bundleIdentifier] = .untouched
            if let reason { lastBlockReasons[bundleIdentifier] = reason }
        }
        guard let currentState = states[bundleIdentifier] else { return }
        switch currentState {
        case .untouched, .temporarilyRevealed:
            return
        case .folded(_, let previousTarget):
            // Only unhide if the target process is still alive with matching bundle identity;
            // never relaunch a quit app just to restore its menu-bar item.
            guard liveCandidates.contains(previousTarget),
                  !backend.isExternallyHidden(bundleIdentifier: bundleIdentifier) else { return }
            _ = backend.setConcealed(false, target: previousTarget)
        }
    }

    /// Releases every item folded by Trio (e.g. before removing an aggregate icon or on app quit).
    func releaseAll(liveCandidates: [MenuBarControlTargetIdentity]) {
        for bundleID in Array(states.keys).sorted() {
            releaseTarget(bundleIdentifier: bundleID, liveCandidates: liveCandidates)
        }
    }

    ///Evaluates whether the macOS 27.3 blue protection capsule may be folded.
    /// Requires verified live activity snapshot, reachable detail UI, independent crash recovery,
    /// and zero collateral impact on Clock / Notification Center / Focus.
    @discardableResult
    func evaluateSystemCapsuleFoldingEligibility(
        activitySnapshot: SystemProtectionActivitySnapshot,
        isDetailEntryReachable: Bool,
        hasIndependentCapsuleCrashRecovery: Bool
    ) -> Bool {
        let eligible: Bool
        switch activitySnapshot {
        case .verified:
            eligible = isDetailEntryReachable
                && hasIndependentCapsuleCrashRecovery
                && backend.capabilities.isSafeToEnable
        case .unavailable:
            eligible = false
        }
        isSystemCapsuleFoldingAllowed = eligible
        return eligible
    }
}

/// Resolution result for top-bar original icon & menu invocation in the aggregate panel (`1.4` & `4.4`).
enum OriginalAppEntryResolution: Equatable, Sendable {
    enum IconSource: Equatable, Sendable {
        /// Live dynamic menu-bar glyph obtained without prompting for extra permissions.
        case dynamicMenuBarGlyph
        /// Static bundle icon fallback (`NSWorkspace.shared.icon`), zero permission prompt.
        case staticApplicationIcon
    }

    enum ActionCapability: Equatable, Sendable {
        /// Unambiguous single `AXExtrasMenuBar` item verified for the target PID; invokes native menu directly.
        case invokeOriginalMenu(target: MenuBarControlTargetIdentity)
        /// Native menu cannot be uniquely targeted while concealed, but folding is active and supports safe temporary reveal.
        case temporaryReveal(bundleIdentifier: String)
        /// App can only be launched/activated (explicitly labelled "打开应用" in UI).
        case openApplicationOnly(bundleIdentifier: String, reason: String)
        /// Target is unavailable (e.g. uninstalled / missing bundle).
        case unavailable(reason: String)
    }

    case resolved(iconSource: IconSource, action: ActionCapability)
}

enum OriginalAppEntryResolver {
    static func resolve(
        bundleIdentifier: String,
        expectedTeamIdentifier: String?,
        isInstalled: Bool,
        hasDynamicGlyphWithoutPrompt: Bool,
        isAccessibilityTrusted: Bool,
        liveCandidates: [MenuBarControlTargetIdentity],
        isCurrentlyFoldedByTrio: Bool,
        canTemporarilyRevealSafely: Bool
    ) -> OriginalAppEntryResolution {
        let iconSource: OriginalAppEntryResolution.IconSource =
            hasDynamicGlyphWithoutPrompt ? .dynamicMenuBarGlyph : .staticApplicationIcon

        guard isInstalled else {
            return .resolved(
                iconSource: .staticApplicationIcon,
                action: .unavailable(reason: "应用已移除")
            )
        }

        let matching = liveCandidates.filter { $0.bundleIdentifier == bundleIdentifier }
        if matching.count > 1 {
            return .resolved(
                iconSource: iconSource,
                action: .openApplicationOnly(bundleIdentifier: bundleIdentifier, reason: "存在多个同名进程，已避免误触原菜单")
            )
        }

        if let target = matching.first {
            if let expectedTeamIdentifier, expectedTeamIdentifier != target.teamIdentifier {
                return .resolved(
                    iconSource: .staticApplicationIcon,
                    action: .unavailable(reason: "应用签名身份已变化，需重新核对")
                )
            }
            if isAccessibilityTrusted {
                if target.statusItemCount == 1 {
                    if isCurrentlyFoldedByTrio && canTemporarilyRevealSafely {
                        return .resolved(
                            iconSource: iconSource,
                            action: .temporaryReveal(bundleIdentifier: bundleIdentifier)
                        )
                    }
                    if !isCurrentlyFoldedByTrio {
                        return .resolved(
                            iconSource: iconSource,
                            action: .invokeOriginalMenu(target: target)
                        )
                    }
                } else if target.statusItemCount > 1, target.statusItemIdentifier == nil {
                    // Multiple indistinguishable status items (measured on Status Trio pid=14031): never guess coordinates!
                    if isCurrentlyFoldedByTrio && canTemporarilyRevealSafely {
                        return .resolved(
                            iconSource: iconSource,
                            action: .temporaryReveal(bundleIdentifier: bundleIdentifier)
                        )
                    }
                    return .resolved(
                        iconSource: iconSource,
                        action: .openApplicationOnly(bundleIdentifier: bundleIdentifier, reason: "该应用包含多个未命名菜单栏图标")
                    )
                }
            } else if isCurrentlyFoldedByTrio && canTemporarilyRevealSafely {
                return .resolved(
                    iconSource: iconSource,
                    action: .temporaryReveal(bundleIdentifier: bundleIdentifier)
                )
            }
        }

        return .resolved(
            iconSource: iconSource,
            action: .openApplicationOnly(bundleIdentifier: bundleIdentifier, reason: "打开应用")
        )
    }
}
