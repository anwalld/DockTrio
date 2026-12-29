import Foundation

/// Normalized unread evidence for a single app member, strictly free of chat body text.
enum AppUnreadEvidence: Codable, Equatable, Hashable, Sendable {
    /// Verified numeric unread count (`0` means confirmed zero unread; `>= 1` means verified count).
    case verifiedCount(Int)
    /// Confirmed unread reminder exists, but exact count cannot be determined
    /// (e.g. dot-only Dock badge `"•"` or attributed new banner without verified numeric badge).
    case unreadUnknownCount
    /// Cannot determine whether unread messages exist (missing permission, expired sample,
    /// or unattributed signal). Never lights a red dot and never claims zero unread.
    case unknown(reason: AppUnreadUnknownReason)
}

enum AppUnreadUnknownReason: String, Codable, Equatable, Hashable, Sendable {
    case permissionRequired
    case permissionNeedsRelaunch
    case sourceExpired
    case unverifiedSemantics
    case notObserved
}

/// Desensitized notification banner observation (contains NO message title or body text).
struct DesensitizedBannerObservation: Codable, Equatable, Hashable, Sendable {
    /// Stable banner identifier (e.g. AXIdentifier UUID or synthetic event token).
    let bannerID: String
    /// Resolved bundle identifier when attribution is unambiguous; `nil` when ambiguous.
    let attributedBundleID: String?
    /// `true` when the element resides inside Notification Center's `AXNotificationListItems` history list.
    let isFromHistoryList: Bool
    /// `true` when a burst of >2 unseen banners arrived simultaneously upon Notification Center opening.
    let isHistoryOpenBurst: Bool
}

/// A label is usable only after the adapter has independently established
/// its meaning for the installed application version. No built-in allowlist.
enum AppDockBadgeSemantics {
    static func classify(_ raw: String?, verifiedUnreadLabel: Bool) -> AppUnreadEvidence {
        guard verifiedUnreadLabel else { return .unknown(reason: .unverifiedSemantics) }
        guard let raw else { return .unknown(reason: .notObserved) }
        let label = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if label == "•" || label == "99+" { return .unreadUnknownCount }
        guard !label.isEmpty, label.utf8.allSatisfy({ (48...57).contains($0) }) else {
            return .unknown(reason: .unverifiedSemantics)
        }
        guard let count = Int(label) else { return .unreadUnknownCount }
        return .verifiedCount(count)
    }
}

/// Shared top-right badge rendered on one aggregate icon.
enum AggregateSharedBadge: Codable, Equatable, Hashable, Sendable {
    case none
    /// Pure red dot without digits (shown whenever at least one active unread member has unknown count).
    case dot
    /// Verified positive total; `formattedText` is `"1"..."99"` or `"99+"`, while `rawTotal` retains the true sum.
    case count(rawTotal: Int)

    var formattedText: String? {
        switch self {
        case .none, .dot:
            return nil
        case .count(let rawTotal):
            guard rawTotal > 0 else { return nil }
            return rawTotal > 99 ? "99+" : "\(rawTotal)"
        }
    }
}

/// Per-member unread detail row surfaced in the aggregate panel.
struct AggregateMemberUnreadDetail: Equatable, Sendable {
    let bundleIdentifier: String
    let countsTowardBadge: Bool
    let evidence: AppUnreadEvidence
    let isClearedLocally: Bool
}

/// Computed unread result for one aggregate icon (shared by icon renderer and panel).
struct AggregateUnreadSummary: Equatable, Sendable {
    let iconID: UUID
    let badge: AggregateSharedBadge
    let memberDetails: [AggregateMemberUnreadDetail]
    let hasUnreadableEnabledMembers: Bool
}

/// Persisted device-local clear baselines and seen banner ring buffer.
///
/// Deliberately excluded from `SettingsPreferenceCatalog` export/import so local
/// reminder confirmations never leak across machines.
struct AppUnreadLocalClearState: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1
    static let maxSeenBannerIDs = 128

    struct MemberClearBaseline: Codable, Equatable, Sendable {
        enum ScopeOrigin: String, Codable, Equatable, Sendable {
            case singleApp
            case wholeIcon
        }

        var origin: ScopeOrigin
        var iconIDAtClear: UUID
        /// Baseline verified count at the moment of clear (lowered monotonically when real count drops).
        var baselineCount: Int?
        /// True when an `.unreadUnknownCount` state was cleared and awaits a fresh banner or count transition.
        var clearedUnknownCountUnread: Bool
        /// Last banner ID acknowledged for this app at clear time.
        var acknowledgedBannerID: String?
    }

    var schemaVersion: Int = Self.currentSchemaVersion
    /// Active icon-wide clear sessions (`iconID -> set of member bundleIDs snapshot at clear`).
    /// Any member of that icon receiving new credible unread evidence lifts `wholeIcon` baselines
    /// across that icon so the full current total (e.g. 10 + 5 + 1 = 16) reappears.
    var activeIconClears: [UUID: Set<String>] = [:]
    var memberBaselines: [String: MemberClearBaseline] = [:]
    var seenBannerIDs: [String] = []
    /// Per-app latest fresh banner ID that has not yet been superseded by a confirmed-zero Dock badge.
    var unacknowledgedBannerByBundle: [String: String] = [:]
}

/// Deterministic serial reducer for unread messages, banner deduplication, and 3-scope local clear.
struct AppUnreadMerger: Sendable {
    private(set) var clearState: AppUnreadLocalClearState

    init(clearState: AppUnreadLocalClearState = AppUnreadLocalClearState()) {
        self.clearState = clearState
    }

    /// Processes a desensitized Notification Center banner signal before render coalescing.
    /// Returns `true` only if the signal produced a new state transition.
    @discardableResult
    mutating func ingestBanner(
        _ banner: DesensitizedBannerObservation,
        iconContainingApp: (String) -> UUID?
    ) -> Bool {
        guard !banner.bannerID.isEmpty else { return false }
        guard !clearState.seenBannerIDs.contains(banner.bannerID) else { return false }
        if banner.isFromHistoryList || banner.isHistoryOpenBurst {
            rememberBannerID(banner.bannerID)
            return false
        }
        rememberBannerID(banner.bannerID)

        guard let bundleID = banner.attributedBundleID, !bundleID.isEmpty else {
            // Unattributed banners must never light a red dot on any app.
            return false
        }

        guard let iconID = iconContainingApp(bundleID) else { return false }
        let previousBanner = clearState.unacknowledgedBannerByBundle[bundleID]
        clearState.unacknowledgedBannerByBundle[bundleID] = banner.bannerID

        liftClearsOnFreshMessage(for: bundleID, in: iconID)
        return previousBanner != banner.bannerID
    }

    /// Updates clear baselines from fresh non-banner evidence (e.g. Dock `AXStatusLabel` or verified API).
    /// - Confirmed count drop (`10 -> 4` or `-> 0`) lowers `baselineCount` without triggering a false alert.
    /// - Confirmed count increase (`10 -> 11` or `4 -> 5`) lifts clear suppression!
    /// - Reading failure (`.unknown`) preserves existing baselines unchanged.
    mutating func reconcileEvidence(
        byBundle rawEvidence: [String: AppUnreadEvidence],
        iconMembers: [UUID: [String]]
    ) {
        var seen = Set<String>()
        for (iconID, bundles) in iconMembers {
            for bundleID in bundles where seen.insert(bundleID).inserted {
                if rawEvidence[bundleID] == .verifiedCount(0) {
                    clearState.unacknowledgedBannerByBundle.removeValue(forKey: bundleID)
                }
                let effective = combinedEvidence(bundleID: bundleID, base: rawEvidence[bundleID])
                switch effective {
                case .verifiedCount(let count):
                    guard var baseline = clearState.memberBaselines[bundleID] else { continue }
                    if count == 0 {
                        // Even an unreadable source at clear time now has a known
                        // empty baseline. A subsequent dot is a fresh reminder.
                        baseline.baselineCount = 0
                        baseline.clearedUnknownCountUnread = false
                        clearState.memberBaselines[bundleID] = baseline
                    } else if let baseCount = baseline.baselineCount {
                        if count < baseCount {
                            // Count decreased while cleared: lower baseline so a future +1 (4 -> 5) triggers!
                            baseline.baselineCount = count
                            clearState.memberBaselines[bundleID] = baseline
                        } else if count > baseCount {
                            // Credible new message arrived!
                            liftClearsOnFreshMessage(for: bundleID, in: iconID)
                        }
                    } else if baseline.clearedUnknownCountUnread {
                        // A better reading alone does not prove a new arrival.
                        baseline.baselineCount = count
                        baseline.clearedUnknownCountUnread = false
                        clearState.memberBaselines[bundleID] = baseline
                    }
                case .unreadUnknownCount:
                    if let baseline = clearState.memberBaselines[bundleID] {
                        let currentBanner = clearState.unacknowledgedBannerByBundle[bundleID]
                        if let currentBanner, currentBanner != baseline.acknowledgedBannerID {
                            liftClearsOnFreshMessage(for: bundleID, in: iconID)
                        } else if !baseline.clearedUnknownCountUnread, (baseline.baselineCount ?? 0) == 0 {
                            liftClearsOnFreshMessage(for: bundleID, in: iconID)
                        }
                    }
                case .unknown:
                    // Reading failure MUST NOT reset or discard an existing baseline.
                    break
                }
            }
        }
    }

    /// Clears a single app's unread display in Trio without touching other members or the source app.
    mutating func clearSingleApp(
        bundleID: String,
        in iconID: UUID,
        currentBaseEvidence: AppUnreadEvidence?
    ) {
        let effective = combinedEvidence(bundleID: bundleID, base: currentBaseEvidence)
        clearState.memberBaselines[bundleID] = makeBaseline(
            origin: .singleApp,
            iconID: iconID,
            effectiveEvidence: effective,
            bundleID: bundleID
        )
    }

    /// Clears an entire aggregate icon. If any member of this icon later receives a new message,
    /// the whole icon's `wholeIcon`-scoped suppressions lift so the full current total is shown.
    mutating func clearWholeIcon(
        iconID: UUID,
        memberBundleIDs: [String],
        currentBaseEvidence: [String: AppUnreadEvidence]
    ) {
        clearState.activeIconClears[iconID] = Set(memberBundleIDs)
        for bundleID in memberBundleIDs {
            let effective = combinedEvidence(bundleID: bundleID, base: currentBaseEvidence[bundleID])
            clearState.memberBaselines[bundleID] = makeBaseline(
                origin: .wholeIcon,
                iconID: iconID,
                effectiveEvidence: effective,
                bundleID: bundleID
            )
        }
    }

    /// Global clear: applies an independent `clearWholeIcon` across every aggregate icon in one pass.
    mutating func clearAllIcons(
        icons: [UUID: [String]],
        currentBaseEvidence: [String: AppUnreadEvidence]
    ) {
        let counts = Dictionary(grouping: icons.values.joined(), by: { $0 }).mapValues(\.count)
        var acknowledged = Set<String>()
        for (iconID, members) in icons {
            let unique = members.filter { counts[$0] == 1 }
            if !unique.isEmpty {
                clearWholeIcon(iconID: iconID, memberBundleIDs: unique, currentBaseEvidence: currentBaseEvidence)
            }
            // Never tie a shared app to an arbitrary icon's group recovery session.
            for id in members where counts[id] != 1 && acknowledged.insert(id).inserted {
                clearSingleApp(bundleID: id, in: iconID, currentBaseEvidence: currentBaseEvidence[id])
            }
        }
    }

    /// A removed binding or changed publisher ends this identity's local
    /// acknowledgment. Temporary uninstalls never enter this path.
    mutating func forgetMember(bundleID: String) {
        clearState.memberBaselines.removeValue(forKey: bundleID)
        clearState.unacknowledgedBannerByBundle.removeValue(forKey: bundleID)
        for iconID in clearState.activeIconClears.keys {
            removeFromClear(bundleID: bundleID, iconID: iconID)
        }
    }

    private mutating func removeFromClear(bundleID: String, iconID: UUID) {
        guard clearState.activeIconClears[iconID]?.remove(bundleID) != nil else { return }
        if clearState.activeIconClears[iconID]?.isEmpty == true {
            clearState.activeIconClears.removeValue(forKey: iconID)
        }
    }

    /// Preserves a migrated member's own confirmation baseline without expanding clear state
    /// to unrelated members of the destination icon.
    mutating func migrateMember(bundleID: String, from sourceIconID: UUID, to destinationIconID: UUID) {
        removeFromClear(bundleID: bundleID, iconID: sourceIconID)
        if var baseline = clearState.memberBaselines[bundleID], baseline.iconIDAtClear == sourceIconID {
            // Convert whole-icon clear to single-app clear on the destination icon so migrating
            // one cleared app never suppresses other apps on destinationIconID.
            baseline.origin = .singleApp
            baseline.iconIDAtClear = destinationIconID
            clearState.memberBaselines[bundleID] = baseline
        }
    }

    /// Evaluates the shared badge and per-member panel breakdown for one aggregate icon.
    func evaluateIcon(
        iconID: UUID,
        orderedMemberBundleIDs: [String],
        unreadEnabledBundleIDs: Set<String>,
        baseEvidence: [String: AppUnreadEvidence]
    ) -> AggregateUnreadSummary {
        var seenMembers = Set<String>()
        var details: [AggregateMemberUnreadDetail] = []
        var totalVerified = 0
        var hasActiveUnknownCount = false
        var hasUnreadableEnabled = false

        for bundleID in orderedMemberBundleIDs where seenMembers.insert(bundleID).inserted {
            let isEnabled = unreadEnabledBundleIDs.contains(bundleID)
            let effective = combinedEvidence(bundleID: bundleID, base: baseEvidence[bundleID])
            let isSuppressed = isMemberSuppressed(bundleID: bundleID, effective: effective)

            details.append(
                AggregateMemberUnreadDetail(
                    bundleIdentifier: bundleID,
                    countsTowardBadge: isEnabled,
                    evidence: effective,
                    isClearedLocally: isSuppressed
                )
            )

            guard isEnabled else { continue }
            switch effective {
            case .verifiedCount(let count):
                if !isSuppressed, count > 0 {
                    let sum = totalVerified.addingReportingOverflow(count)
                    if sum.overflow { hasActiveUnknownCount = true }
                    else { totalVerified = sum.partialValue }
                }
            case .unreadUnknownCount:
                if !isSuppressed {
                    hasActiveUnknownCount = true
                }
            case .unknown:
                hasUnreadableEnabled = true
            }
        }

        let badge: AggregateSharedBadge
        if hasActiveUnknownCount {
            badge = .dot
        } else if totalVerified > 0 {
            badge = .count(rawTotal: totalVerified)
        } else {
            badge = .none
        }

        return AggregateUnreadSummary(
            iconID: iconID,
            badge: badge,
            memberDetails: details,
            hasUnreadableEnabledMembers: hasUnreadableEnabled
        )
    }

    // MARK: - Private helpers

    private func combinedEvidence(bundleID: String, base: AppUnreadEvidence?) -> AppUnreadEvidence {
        let resolvedBase = base ?? .unknown(reason: .notObserved)
        let hasFreshBanner = clearState.unacknowledgedBannerByBundle[bundleID] != nil
        switch resolvedBase {
        case .verifiedCount(let count):
            if count > 0 { return .verifiedCount(count) }
            // Verified numeric Dock badge is 0; if a fresh banner arrived while Dock badge is disabled/silent,
            // keep numeric 0 ONLY when no unacknowledged banner exists; if a banner arrived after the last 0
            // check, reconcileEvidence clears unacknowledgedBanner when verifiedCount(0) is freshly confirmed.
            return hasFreshBanner ? .unreadUnknownCount : .verifiedCount(0)
        case .unreadUnknownCount:
            return .unreadUnknownCount
        case .unknown(let reason):
            // A verified attributed banner proves unread presence even when Dock badge is unreadable!
            return hasFreshBanner ? .unreadUnknownCount : .unknown(reason: reason)
        }
    }

    private func isMemberSuppressed(bundleID: String, effective: AppUnreadEvidence) -> Bool {
        guard let baseline = clearState.memberBaselines[bundleID] else { return false }
        switch effective {
        case .verifiedCount(let count):
            guard count > 0 else { return false }
            if let baseCount = baseline.baselineCount {
                return count <= baseCount
            }
            return baseline.clearedUnknownCountUnread
        case .unreadUnknownCount:
            let currentBanner = clearState.unacknowledgedBannerByBundle[bundleID]
            if let currentBanner, currentBanner != baseline.acknowledgedBannerID {
                return false
            }
            return baseline.clearedUnknownCountUnread || (baseline.baselineCount ?? 0) > 0
        case .unknown:
            return true
        }
    }

    private func makeBaseline(
        origin: AppUnreadLocalClearState.MemberClearBaseline.ScopeOrigin,
        iconID: UUID,
        effectiveEvidence: AppUnreadEvidence,
        bundleID: String
    ) -> AppUnreadLocalClearState.MemberClearBaseline {
        let ackBanner = clearState.unacknowledgedBannerByBundle[bundleID]
        switch effectiveEvidence {
        case .verifiedCount(let count):
            return .init(
                origin: origin,
                iconIDAtClear: iconID,
                baselineCount: count,
                clearedUnknownCountUnread: false,
                acknowledgedBannerID: ackBanner
            )
        case .unreadUnknownCount:
            return .init(
                origin: origin,
                iconIDAtClear: iconID,
                baselineCount: nil,
                clearedUnknownCountUnread: true,
                acknowledgedBannerID: ackBanner
            )
        case .unknown:
            return .init(
                origin: origin,
                iconIDAtClear: iconID,
                baselineCount: 0,
                clearedUnknownCountUnread: true,
                acknowledgedBannerID: ackBanner
            )
        }
    }

    private mutating func liftClearsOnFreshMessage(for bundleID: String, in iconID: UUID) {
        if let baseline = clearState.memberBaselines[bundleID] {
            switch baseline.origin {
            case .singleApp:
                clearState.memberBaselines.removeValue(forKey: bundleID)
            case .wholeIcon:
                liftWholeIconClear(iconID: baseline.iconIDAtClear)
            }
        } else if clearState.activeIconClears[iconID]?.contains(bundleID) == true {
            liftWholeIconClear(iconID: iconID)
        }
    }

    private mutating func liftWholeIconClear(iconID: UUID) {
        clearState.activeIconClears.removeValue(forKey: iconID)
        for (member, baseline) in clearState.memberBaselines
        where baseline.origin == .wholeIcon && baseline.iconIDAtClear == iconID {
            clearState.memberBaselines.removeValue(forKey: member)
        }
    }

    private mutating func rememberBannerID(_ id: String) {
        clearState.seenBannerIDs.append(id)
        if clearState.seenBannerIDs.count > AppUnreadLocalClearState.maxSeenBannerIDs {
            let overflow = clearState.seenBannerIDs.count - AppUnreadLocalClearState.maxSeenBannerIDs
            clearState.seenBannerIDs.removeFirst(overflow)
        }
    }
}
