import CoreGraphics
import Foundation

struct AppObservation: Equatable, Sendable {
    let condition: AppCondition
    let sequence: UInt64
    static let unknown = Self(condition: .unknown, sequence: 0)

    func outranks(_ other: Self) -> Bool {
        (condition.priority, sequence) > (other.condition.priority, other.sequence)
    }
}

struct AppTaskResults: Sendable {
    enum Recovery { case immediate, delayed(TimeInterval), acknowledge }
    struct Result: Identifiable, Equatable, Sendable {
        let id: UUID
        let app: String
        let observation: AppObservation
        let deadline: TimeInterval?
    }
    private(set) var results: [Result] = []
    private var seen: [UUID] = []

    mutating func finish(id: UUID, app: String, outcome: AppObservation, recovery: Recovery, now: TimeInterval) {
        guard !seen.contains(id), !results.contains(where: { $0.id == id }) else { return }
        seen.append(id)
        if seen.count > 256 { seen.removeFirst() }
        let deadline: TimeInterval?
        switch recovery {
        case .immediate: return
        case .delayed(let delay): deadline = now + delay
        case .acknowledge: deadline = nil
        }
        results.append(.init(id: id, app: app, observation: outcome, deadline: deadline))
    }

    mutating func acknowledge(_ id: UUID) { results.removeAll { $0.id == id } }
    mutating func expire(at time: TimeInterval) { results.removeAll { ($0.deadline ?? .infinity) <= time } }
}

extension AppStatusMember {
    // Position bindings always have a process state. Optional adapters add detail
    // without changing the user's persisted opt-ins, including legacy bindings.
    var observationSignals: [AppSignal] {
        guard position != nil else { return [] }
        return AppSignal.allCases.filter { $0 == .running || ($0 != .messages && signals.contains($0)) }
    }
}

struct AppStatusRow: Equatable, Identifiable, Sendable {
    let member: AppStatusMember
    let app: DiscoveredApp?
    let observations: [AppObservation]
    let unread: AggregateMemberUnreadDetail?
    let results: [AppTaskResults.Result]
    var connectionRestricted = false
    var id: String { member.id }
    var name: String { app?.name ?? id }
    var observationSignals: [AppSignal] { member.observationSignals }
    /// A badge changes the winning app's color, never the order of shared slots or task results.
    func displayColor(for state: AppCondition) -> IconRGBA {
        if state == .active || state == .stopped, member.readsBadge,
           let unread, unread.countsTowardBadge, !unread.isClearedLocally {
            switch unread.evidence {
            case .verifiedCount(1...), .unreadUnknownCount: return member.color(for: .attention)
            default: break
            }
        }
        return member.color(for: state)
    }

    var dominant: AppObservation {
        (observations + results.map(\.observation)).reduce(.unknown) { best, next in
            // A verified tunnel is more specific than this same app's process state.
            if next.condition == .tunnel && best.condition == .active { return next }
            if next.condition == .active && best.condition == .tunnel { return best }
            return next.outranks(best) ? next : best
        }
    }
    var incomplete: Bool {
        if member.position == nil { return false }
        if app == nil || connectionRestricted { return true }
        if observations.contains(where: { $0.condition == .unknown }) { return true }
        if let unread, unread.countsTowardBadge, case .unknown = unread.evidence { return true }
        return false
    }
}

struct AppStatusPresentation: Equatable, Identifiable, Sendable {
    let icon: AppStatusIcon
    let rows: [AppStatusRow]
    let scene: IconSceneState
    let activity: SystemProtectionActivitySnapshot
    var bottomPercent: Int? = nil
    var unreadSummary: AggregateUnreadSummary? = nil
    var id: UUID { icon.id }
    var available: Bool { rows.isEmpty || !icon.metricDemand.isEmpty || rows.contains { $0.app != nil } }

    struct Section: Identifiable {
        let id: Int?
        let rows: [AppStatusRow]
        var incomplete: Bool { rows.contains { $0.incomplete } }
    }

    var panelRows: [AppStatusRow] {
        guard let ids = icon.panelAppIDs else { return rows }
        return ids.compactMap { id in rows.first { $0.id == id } }
    }

    var sections: [Section] { sections(for: rows) }
    var panelSections: [Section] { sections(for: panelRows) }

    private func sections(for rows: [AppStatusRow]) -> [Section] {
        let grouped = Dictionary(grouping: rows) { $0.member.position }
        return ((0...icon.pointCount).map(Optional.some) + [nil]).compactMap { slot in
            grouped[slot].map { Section(id: slot, rows: $0) }
        }
    }
}

enum AppStatusArtwork: Sendable {
    case template(CGImage)
    case application(CGImage)

    var image: CGImage {
        switch self {
        case .template(let image), .application(let image): image
        }
    }

    var isTemplate: Bool {
        if case .template = self { return true }
        return false
    }
}

extension IconPresentationMapper {
    static func aggregate(icon: AppStatusIcon, rows: [AppStatusRow], badge: AggregateSharedBadge,
                          activity: SystemProtectionActivitySnapshot, bottomPercent: Int? = nil,
                          readings: [AggregationMetric: AggregationMetric.Reading] = [:],
                          artwork: (DiscoveredApp) -> AppStatusArtwork? = { _ in nil }) -> IconSceneState {
        var images: [Int: CGImage] = [:]
        var templateSlots = Set<Int>()
        var centerValue: Int?
        func winner(_ position: Int) -> (AppCondition, IconRGBA)? {
            let selected = rows.filter { $0.member.occupies(position) && $0.app != nil }.reduce(nil as AppStatusRow?) { best, row in
                guard let best else { return row }
                return icon.outranks(row.dominant, best.dominant) ? row : best
            }
            var leading = selected?.dominant
            var metric: AggregationMetric.Reading?
            for kind in AggregationMetric.allCases where icon.metrics[position]?.contains(kind) == true {
                let reading = readings[kind] ?? .init(state: .unknown)
                let candidate = AppObservation(condition: reading.state, sequence: 0)
                if leading.map({ icon.outranks(candidate, $0) }) ?? true {
                    metric = reading
                    leading = candidate
                }
            }
            if let metric {
                if position == 0 { centerValue = metric.percent }
                return (metric.state, metric.state.color)
            }
            if let app = selected?.app, let source = artwork(app) {
                images[position] = source.image
                if source.isTemplate { templateSlots.insert(position) }
            }
            guard let selected else { return nil }
            let state = selected.dominant.condition
            return (state, selected.displayColor(for: state))
        }
        let center: AggregateCenterVisual
        if let (state, color) = winner(0) {
            center = state == .unknown ? .unknownQuestionMark : .statusDisc(color: color, symbolName: nil)
        } else {
            center = .foldOnlyContainerGlyph
        }
        let points: [AggregateOuterPointVisual] = (0..<icon.pointCount).map { index in
            guard let (state, color) = winner(index + 1), state != .unknown else { return .unknownHollow }
            return .filled(color: color)
        }
        var activityKinds: [Set<SystemProtectionAccessKind>] = []
        let bottom: AggregateBottomActivityVisual
        switch icon.bottomSource {
        case .none: bottom = .hidden
        case .activity:
            bottom = AggregateIconSceneState.bottomVisual(from: activity, enabled: true)
            activityKinds = activity.verifiedSources?.prefix(AggregateIconSceneState.footerDotLimit).map(\.accessKinds) ?? []
        case .unreadDots, .unreadLength:
            switch badge {
            case .none:
                let enabled = rows.compactMap(\.unread).filter(\.countsTowardBadge)
                let known = !enabled.isEmpty && enabled.allSatisfy {
                    if case .unknown = $0.evidence { return false }
                    return true
                }
                bottom = known ? .unreadDots(count: 0) : .unavailable
            case .dot:
                bottom = .unreadSignal
            case .count(let total):
                bottom = icon.bottomSource == .unreadDots
                    ? .unreadDots(count: total)
                    : .unreadLength(count: total, degreesPerItem: icon.unreadDegreesPerItem)
            }
        case .battery, .volume:
            if let bottomPercent, (0...100).contains(bottomPercent) { bottom = .metric(percent: bottomPercent) }
            else { bottom = .unavailable }
        }
        let visibleBadge: AggregateSharedBadge
        if !icon.showsUnreadBadge { visibleBadge = .none }
        else if icon.unreadDotOnly && badge != .none { visibleBadge = .dot }
        else if case .count(let total) = badge { visibleBadge = .count(rawTotal: min(100, total)) }
        else { visibleBadge = badge }
        var composite = AggregateIconSceneState(pointCount: icon.pointCount, points: points, center: center,
                                              bottomActivity: bottom, badge: visibleBadge,
                                              slotScales: icon.slotScales, artwork: images, templateSlots: templateSlots,
                                              centerSizePercentage: icon.centerSizePercentage,
                                              footerStrokePercentage: icon.footerStrokePercentage,
                                              activityKinds: activityKinds)
        composite.centerPercent = centerValue
        composite.style = icon.style
        composite.showsTrack = icon.showsTrack
        composite.showsCenter = icon.showsCenter
        if icon.style == .text || icon.style == .iconAndText {
            switch icon.bottomSource {
            case .battery, .volume: composite.valueText = bottomPercent.map { "\($0)%" } ?? "—"
            case .unreadDots, .unreadLength:
                switch badge {
                case .count(let count): composite.valueText = count > 99 ? "99+" : String(count)
                case .dot: composite.valueText = "•"
                case .none: composite.valueText = "0"
                }
            case .activity, .none: composite.valueText = centerValue.map { "\($0)%" } ?? String(icon.displayName.prefix(5))
            }
        }
        return IconSceneState(aggregate: composite)
    }
}
