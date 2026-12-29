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
    // Old unplaced members must remain silent until explicitly opted into badge-only display.
    var independentBadge: Bool?
    var additionalPositions: Set<Int>?

    var isIconSource: Bool { position != nil || displacedFrom != nil }

    var readsBadge: Bool {
        signals.contains(.messages) && (position != nil || independentBadge == true)
    }

    func occupies(_ slot: Int) -> Bool {
        position == slot || (position != nil && additionalPositions?.contains(slot) == true)
    }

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

enum AggregationStyle: String, Codable, CaseIterable, Sendable {
    case ring, icon, text, iconAndText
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

    // An explicit list (even []) owns panel order and visibility. Only a new icon
    // binding adds a default shortcut. Repositioning cannot undo a user's removal.
    var panelAppIDs: [String]?
    var name: String?
    var showsInMenuBar = true
    var panelOptions: AppStatusPanelOptions?
    var unreadDotOnly = false
    var style: AggregationStyle = .ring
    var metrics: [Int: Set<AggregationMetric>] = [:]
    var priority: [AppCondition]?
    var showsTrack = true
    var showsCenter = true

    var panelMembers: [AppStatusMember] {
        guard let panelAppIDs else {
            // Legacy list-only members were shortcuts. Standalone badge readers are opt-in.
            return members.filter { $0.isIconSource || !$0.readsBadge }
        }
        return panelAppIDs.compactMap { id in members.first { $0.id == id } }
    }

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
                if let retained = members[index].additionalPositions?.filter({ $0 <= count }).min() {
                    members[index].additionalPositions?.remove(retained)
                    members[index].additionalPositions?.insert(slot)
                    members[index].position = retained
                    continue
                }
                members[index].displacedFrom = slot
                members[index].position = nil
            } else if let slot = members[index].displacedFrom, slot <= count, !occupied.contains(slot) {
                members[index].additionalPositions?.remove(slot)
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
        panelAppIDs = try fields.decodeIfPresent([String].self, forKey: .panelAppIDs)
        name = try fields.decodeIfPresent(String.self, forKey: .name)
        showsInMenuBar = try fields.decodeIfPresent(Bool.self, forKey: .showsInMenuBar) ?? true
        panelOptions = try fields.decodeIfPresent(AppStatusPanelOptions.self, forKey: .panelOptions)
        metrics = try fields.decodeIfPresent([Int: Set<AggregationMetric>].self, forKey: .metrics) ?? [:]
        priority = try fields.decodeIfPresent([AppCondition].self, forKey: .priority)
        style = try fields.decodeIfPresent(AggregationStyle.self, forKey: .style) ?? .ring
        showsTrack = try fields.decodeIfPresent(Bool.self, forKey: .showsTrack) ?? true
        showsCenter = try fields.decodeIfPresent(Bool.self, forKey: .showsCenter) ?? true
        unreadDotOnly = try fields.decodeIfPresent(Bool.self, forKey: .unreadDotOnly) ?? false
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
    var hidesSystemIcon: Bool?

    var isValid: Bool {
        guard version == 1, nextNumber > 0, nextNumber < Int.max,
              dockID == nil || icons.contains(where: { $0.id == dockID }) else { return false }
        var ids = Set<UUID>(), numbers = Set<Int>()
        var identities = [String: AppStatusMember]()
        for icon in icons {
            guard ids.insert(icon.id).inserted, numbers.insert(icon.number).inserted,
                  (1..<nextNumber).contains(icon.number),
                  (0...6).contains(icon.pointCount),
                  AppStatusIcon.unreadDegreesRange.contains(icon.unreadDegreesPerItem),
                  icon.centerSizePercentage.map({ IconCenterSizingPolicy.percentageRange.contains($0) }) ?? true,
                  icon.footerStrokePercentage.map({ IconStrokeSizingPolicy.interactiveScaleRange.contains($0) }) ?? true,
                  icon.slotScales.allSatisfy({ (0...6).contains($0.key) && AppStatusIcon.slotScaleRange.contains($0.value) }),
                  icon.iconSize.map({ $0.isFinite && AppStatusIcon.iconSizeRange.contains($0) }) ?? true else { return false }
            if let order = icon.priority, order.count != AppCondition.allCases.count ||
                Set(order) != Set(AppCondition.allCases) { return false }
            guard icon.metrics.keys.allSatisfy({ (0...6).contains($0) }), (icon.name?.count ?? 0) <= 64, icon.panelOptions?.isValid != false else { return false }
            if let panel = icon.panelAppIDs {
                guard Set(panel).count == panel.count, Set(panel).isSubset(of: icon.members.map(\.id)) else { return false }
            }
            var apps = Set<String>()
            for member in icon.members {
                let key = member.id.lowercased()
                if let other = identities[key], other.id != member.id || other.team != member.team { return false }
                identities[key] = member
                guard !member.id.isEmpty, member.id.count <= 255,
                      member.id.allSatisfy({ $0.isLetter || $0.isNumber || ".-_".contains($0) }),
                      apps.insert(key).inserted,
                      member.additionalPositions?.allSatisfy({ (0...6).contains($0) && $0 != member.position }) ?? true,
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

    mutating func remove(app: String, from iconID: UUID, confirmed: Bool) {
        guard confirmed, let i = icons.firstIndex(where: { $0.id == iconID }),
              let j = icons[i].members.firstIndex(where: { $0.id == app }) else { return }
        let shortcuts = icons[i].panelMembers.map(\.id)
        if shortcuts.contains(app) || icons[i].members[j].independentBadge == true {
            icons[i].panelAppIDs = shortcuts
            icons[i].members[j].additionalPositions = nil
            icons[i].members[j].position = nil
            icons[i].members[j].displacedFrom = nil
        } else {
            icons[i].members.remove(at: j)
        }
    }

    mutating func removePanelApp(_ id: String, from iconID: UUID) {
        guard let i = icons.firstIndex(where: { $0.id == iconID }),
              icons[i].panelMembers.contains(where: { $0.id == id }) else { return }
        icons[i].panelAppIDs = icons[i].panelMembers.map(\.id).filter { $0 != id }
        icons[i].members.removeAll { $0.id == id && !$0.isIconSource && !$0.readsBadge }
    }

    @discardableResult
    mutating func addPanelApp(_ candidate: AppStatusMember, to iconID: UUID) -> Bool {
        guard let i = icons.firstIndex(where: { $0.id == iconID }) else { return false }
        var copy = self
        var ids = icons[i].panelMembers.map(\.id)
        guard !ids.contains(candidate.id) else { return false }
        if let previous = icons[i].members.first(where: { $0.id == candidate.id }) {
            guard previous.team == candidate.team else { return false }
        } else {
            copy.icons[i].members.append(.init(id: candidate.id, team: candidate.team, position: nil))
        }
        ids.append(candidate.id)
        copy.icons[i].panelAppIDs = ids
        guard copy.isValid else { return false }
        self = copy
        return true
    }

    mutating func setBadge(_ enabled: Bool, for app: AppStatusMember, in iconID: UUID) {
        guard let i = icons.firstIndex(where: { $0.id == iconID }) else { return }
        icons[i].panelAppIDs = icons[i].panelMembers.map(\.id)
        if let j = icons[i].members.firstIndex(where: { $0.id == app.id && $0.team == app.team }) {
            if enabled {
                icons[i].members[j].independentBadge = true
                icons[i].members[j].signals.insert(.messages)
            } else {
                icons[i].members[j].independentBadge = nil
                icons[i].members[j].signals.remove(.messages)
                if icons[i].members[j].position == nil && icons[i].members[j].displacedFrom == nil &&
                    icons[i].panelAppIDs?.contains(app.id) != true {
                    icons[i].members.remove(at: j)
                }
            }
        } else if enabled {
            icons[i].members.append(.init(id: app.id, team: app.team, position: nil,
                                          signals: [.messages], independentBadge: true))
        }
    }

    /// Each icon owns its own design. Only moving an existing position within it needs confirmation.
    /// Selecting an app at another point must not move it away from its existing points.
    mutating func addAtPosition(_ app: DiscoveredApp, slot: Int, in iconID: UUID) -> Bool {
        guard let i = icons.firstIndex(where: { $0.id == iconID }),
              (0...icons[i].pointCount).contains(slot) else { return false }
        if let j = icons[i].members.firstIndex(where: { $0.id == app.id && $0.position != nil }) {
            let member = icons[i].members[j]
            guard app.matches(member), !member.occupies(slot) else { return false }
            icons[i].members[j].additionalPositions = (member.additionalPositions ?? []).union([slot])
            return true
        }
        return bind(.init(id: app.id, team: app.team, position: slot), to: iconID, supported: app.signals)
    }

    @discardableResult
    mutating func bind(_ candidate: AppStatusMember, to destination: UUID?, confirmed: Bool = false,
                       supported: Set<AppSignal> = [.running]) -> Bool {
        var copy = self
        if let destination {
            guard let i = icons.firstIndex(where: { $0.id == destination }) else { return false }
            if candidate.position == nil && !confirmed { return addPanelApp(candidate, to: destination) }
            var shortcuts = icons[i].panelMembers.map(\.id)
            if let j = icons[i].members.firstIndex(where: { $0.id == candidate.id }) {
                var member = icons[i].members[j]
                guard member.team == candidate.team, confirmed || member.position == nil else { return false }
                if (!member.isIconSource || candidate.position == nil), !shortcuts.contains(candidate.id) {
                    shortcuts.append(candidate.id)
                }
                if member.position != candidate.position || member.displacedFrom != nil {
                    if let slot = candidate.position { member.additionalPositions?.remove(slot) }
                    else { member.additionalPositions = nil }
                    member.position = candidate.position
                    member.displacedFrom = nil
                    member.inheritBehavior(in: icons[i], supported: supported)
                }
                copy.icons[i].members[j] = member
            } else {
                var member = candidate
                member.inheritBehavior(in: icons[i], supported: supported)
                copy.icons[i].members.append(member)
                shortcuts.append(candidate.id)
            }
            copy.icons[i].panelAppIDs = shortcuts
        } else {
            guard nextNumber < Int.max - 1 else { return false }
            copy.icons.append(.init(id: UUID(), number: nextNumber, pointCount: candidate.position == nil ? 0 : 4,
                                    members: [candidate], panelAppIDs: [candidate.id]))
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
