import Foundation

enum AppSignal: String, CaseIterable, Codable, Sendable {
    case running, connection, messages, task, media, value
}

enum AppCondition: String, CaseIterable, Codable, Sendable {
    case attention, error, completed, busy, tunnel, active, idle, stopped, unknown

    var priority: Int {
        switch self {
        case .attention: 6
        case .error: 5
        case .completed: 4
        case .busy: 3
        case .active, .tunnel: 2
        case .idle, .stopped: 1
        case .unknown: 0
        }
    }

    var color: IconRGBA {
        switch self {
        case .attention: AggregateBuiltInPalette.actionRequiredOrange
        case .error: AggregateBuiltInPalette.errorRed
        case .completed, .active: AggregateBuiltInPalette.activeGreen
        case .busy: AggregateBuiltInPalette.inProgressYellow
        case .tunnel: AggregateBuiltInPalette.tunPurple
        case .idle: AggregateBuiltInPalette.idleBlue
        case .stopped, .unknown: AggregateBuiltInPalette.notRunning
        }
    }
}

struct AppStatusMember: Identifiable, Codable, Equatable, Sendable {
    let id: String // Bundle identifier. Team pins the publisher across updates.
    let team: String?
    // Equal non-nil positions form one flat group. Zero is the center.
    var position: Int?
    var displacedFrom: Int?
    var signals: Set<AppSignal> = [.running]
    var colors: [String: IconRGBA] = [:]
    var wantsFolding = false

    mutating func inheritBehavior(in icon: AppStatusIcon, supported: Set<AppSignal>) {
        guard let position, let template = icon.members.first(where: {
            $0.position == position && $0.id != id
        }) else { return }
        // Discovery excludes messages from supported. Preserve an existing opt-in on moves.
        let inherited = template.signals.intersection(supported)
        if !inherited.isEmpty { signals = inherited.union(signals.intersection([.messages])) }
    }

    func color(for state: AppCondition) -> IconRGBA { colors[state.rawValue] ?? state.color }
}

enum AppStatusBottomSource: String, CaseIterable, Codable, Sendable {
    case none, activity, battery, volume, unreadDots, unreadLength
}

struct AppStatusIcon: Identifiable, Codable, Equatable, Sendable {
    static let iconSizeRange: ClosedRange<Double> = 16...36

    let id: UUID
    let number: Int
    var pointCount: Int
    var members: [AppStatusMember]
    var bottomSource: AppStatusBottomSource = .none
    static let unreadDegreesRange: ClosedRange<Double> = 1...30
    var unreadDegreesPerItem: Double = 6
    var showsUnreadBadge = true
    var showsMagnifiedPreview = false
    /// Optional Status Trio panel sections (`PopupSection.rawValue`) shown inside this aggregate icon's panel.
    var panelSections: [String] = []

    var showsActivity: Bool {
        get { bottomSource == .activity }
        set { bottomSource = newValue ? .activity : .none }
    }

    static let slotScaleRange: ClosedRange<Double> = 0.75...1.25
    var slotScales: [Int: Double] = [:]

    // Missing percentages select the original aggregate renderer on old documents.
    var centerSizePercentage: Double? = 1
    var footerStrokePercentage: Double? = 1

    func scale(at slot: Int) -> Double {
        if slot == 0, let centerSizePercentage { return centerSizePercentage }
        return slotScales[slot] ?? 1
    }

    mutating func setCenterSizePercentage(_ value: Double) {
        guard value.isFinite else { return }
        slotScales[0] = nil
        centerSizePercentage = IconCenterSizingPolicy.normalizedPercentage(value)
    }

    mutating func setFooterStrokePercentage(_ value: Double) {
        guard value.isFinite else { return }
        let range = IconStrokeSizingPolicy.interactiveScaleRange
        footerStrokePercentage = min(range.upperBound, max(range.lowerBound, value))
    }

    /// Slot zero here explicitly requests the legacy raw scale.

    mutating func setScale(_ value: Double, at slot: Int) {
        guard (0...6).contains(slot), value.isFinite else { return }
        if slot == 0 { centerSizePercentage = nil }
        let range = Self.slotScaleRange
        slotScales[slot] = value == 1 ? nil : min(range.upperBound, max(range.lowerBound, value))
    }

    mutating func resetScales() {
        slotScales.removeAll()
        centerSizePercentage = 1
        footerStrokePercentage = 1
    }

    /// Optional per-icon menu-bar size override in points (`16...36`).
    /// When `nil`, the icon follows Trio's main menu-bar icon size (`SettingsStore.iconSize`).
    var iconSize: Double? = nil

    func resolvedIconSize(defaultSize: Double) -> CGFloat {
        let raw = iconSize ?? defaultSize
        let clamped = min(
            Self.iconSizeRange.upperBound,
            max(Self.iconSizeRange.lowerBound, raw.isFinite ? raw : 24)
        )
        return CGFloat(clamped.rounded())
    }

    mutating func resize(to count: Int) {
        guard (0...6).contains(count) else { return }
        let occupied = Set(members.compactMap(\.position))
        for index in members.indices {
            if let slot = members[index].position, slot > count {
                members[index].displacedFrom = slot
                members[index].position = nil
            } else if let slot = members[index].displacedFrom, slot <= count, !occupied.contains(slot) {
                members[index].position = slot
                members[index].displacedFrom = nil
            }
        }
        pointCount = count
    }
}

extension AppStatusIcon {
    // Older v1 documents only stored showsActivity. Explicit bottomSource takes precedence.
    private enum LegacyKey: CodingKey { case showsActivity }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        id = try fields.decode(UUID.self, forKey: .id)
        number = try fields.decode(Int.self, forKey: .number)
        pointCount = try fields.decode(Int.self, forKey: .pointCount)
        members = try fields.decode([AppStatusMember].self, forKey: .members)
        iconSize = try fields.decodeIfPresent(Double.self, forKey: .iconSize)
        if fields.contains(.unreadDegreesPerItem) {
            unreadDegreesPerItem = try fields.decode(Double.self, forKey: .unreadDegreesPerItem)
        }
        if fields.contains(.showsUnreadBadge) {
            showsUnreadBadge = try fields.decode(Bool.self, forKey: .showsUnreadBadge)
        }
        showsMagnifiedPreview = try fields.decodeIfPresent(Bool.self, forKey: .showsMagnifiedPreview) ?? false
        panelSections = try fields.decodeIfPresent([String].self, forKey: .panelSections) ?? []
        if fields.contains(.bottomSource) {
            bottomSource = try fields.decode(AppStatusBottomSource.self, forKey: .bottomSource)
        } else {
            let legacy = try decoder.container(keyedBy: LegacyKey.self)
            bottomSource = (try legacy.decodeIfPresent(Bool.self, forKey: .showsActivity) ?? false) ? .activity : .none
        }
        centerSizePercentage = try fields.decodeIfPresent(Double.self, forKey: .centerSizePercentage)
        footerStrokePercentage = try fields.decodeIfPresent(Double.self, forKey: .footerStrokePercentage)
        if fields.contains(.slotScales) {
            slotScales = try fields.decode([Int: Double].self, forKey: .slotScales)
        }
    }
}

struct AppStatusConfiguration: Codable, Equatable, Sendable {
    static let key = "appStatusGroupsV1"
    var version = 1
    var icons: [AppStatusIcon] = []
    var nextNumber = 1
    var dockID: UUID?

    var isValid: Bool {
        guard version == 1, nextNumber > 0, nextNumber < Int.max,
              dockID == nil || icons.contains(where: { $0.id == dockID }) else { return false }
        var ids = Set<UUID>(), numbers = Set<Int>(), apps = Set<String>()
        for icon in icons {
            guard ids.insert(icon.id).inserted, numbers.insert(icon.number).inserted,
                  (1..<nextNumber).contains(icon.number), !icon.members.isEmpty,
                  (0...6).contains(icon.pointCount),
                  AppStatusIcon.unreadDegreesRange.contains(icon.unreadDegreesPerItem),
                  icon.centerSizePercentage.map({ IconCenterSizingPolicy.percentageRange.contains($0) }) ?? true,
                  icon.footerStrokePercentage.map({ IconStrokeSizingPolicy.interactiveScaleRange.contains($0) }) ?? true,
                  icon.slotScales.allSatisfy({ (0...6).contains($0.key) && AppStatusIcon.slotScaleRange.contains($0.value) }),
                  icon.iconSize.map({ $0.isFinite && AppStatusIcon.iconSizeRange.contains($0) }) ?? true else { return false }
            for member in icon.members {
                guard !member.id.isEmpty, member.id.count <= 255,
                      member.id.allSatisfy({ $0.isLetter || $0.isNumber || ".-_".contains($0) }),
                      apps.insert(member.id.lowercased()).inserted,
                      member.position.map({ (0...icon.pointCount).contains($0) }) ?? true,
                      member.displacedFrom.map({ (1...6).contains($0) && member.position == nil }) ?? true,
                      member.colors.allSatisfy({ AppCondition(rawValue: $0.key) != nil &&
                          $0.value.alpha == 1 && $0.value == $0.value.normalized() }) else { return false }
            }
        }
        return true
    }

    static func decode(_ data: Data?) -> Self? {
        guard let data, let value = try? JSONDecoder().decode(Self.self, from: data), value.isValid else { return nil }
        return value
    }

    func owner(of app: String) -> AppStatusIcon? {
        icons.first { icon in icon.members.contains { $0.id == app } }
    }

    mutating func remove(iconID: UUID) {
        icons.removeAll { $0.id == iconID }
        if dockID == iconID { dockID = nil }
    }

    mutating func remove(app: String, confirmed: Bool) {
        guard confirmed, let index = icons.firstIndex(where: { $0.members.contains { $0.id == app } }) else { return }
        icons[index].members.removeAll { $0.id == app }
        if icons[index].members.isEmpty { remove(iconID: icons[index].id) }
    }

    /// A nil destination creates an icon atomically with its first member.
    @discardableResult
    mutating func bind(_ candidate: AppStatusMember, to destination: UUID?, confirmed: Bool = false,
                       supported: Set<AppSignal> = [.running]) -> Bool {
        var copy = self
        var member = candidate
        let source = owner(of: candidate.id)
        if let source, let previous = source.members.first(where: { $0.id == candidate.id }) {
            guard confirmed, previous.team == candidate.team else { return false }
            member = previous
            member.position = candidate.position
            member.displacedFrom = nil
            if source.id == destination, let i = copy.icons.firstIndex(where: { $0.id == destination }),
               let j = copy.icons[i].members.firstIndex(where: { $0.id == member.id }) {
                if previous.position != member.position {
                    member.inheritBehavior(in: copy.icons[i], supported: supported)
                }
                copy.icons[i].members[j] = member
                guard copy.isValid else { return false }
                self = copy
                return true
            }
            copy.remove(app: member.id, confirmed: true)
        }
        if let destination {
            guard let i = copy.icons.firstIndex(where: { $0.id == destination }) else { return false }
            if source == nil { member.inheritBehavior(in: copy.icons[i], supported: supported) }
            copy.icons[i].members.append(member)
        } else {
            guard nextNumber < Int.max - 1 else { return false }
            copy.icons.append(.init(id: UUID(), number: nextNumber, pointCount: member.position == nil ? 0 : 4,
                                    members: [member]))
            copy.nextNumber += 1
        }
        guard copy.isValid else { return false }
        self = copy
        return true
    }

    func merging(_ incoming: Self) -> (value: Self, skipped: [Int]) {
        var result = self
        var skipped = [Int]()
        for icon in incoming.icons {
            var copy = result
            copy.icons.append(icon)
            copy.nextNumber = max(copy.nextNumber, incoming.nextNumber)
            guard copy.isValid else { skipped.append(icon.number); continue }
            if icon.id == incoming.dockID, copy.dockID == nil { copy.dockID = icon.id }
            result = copy
        }
        return (result, skipped)
    }
}
