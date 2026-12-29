import Foundation

@MainActor
func aggregationText(_ localization: Localization, _ chinese: String, _ english: String) -> String {
    switch localization.resolvedLanguage {
    case .simplifiedChinese, .traditionalChinese: return chinese
    default: return english
    }
}

extension AppStatusIcon {
    var displayName: String {
        let value = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? "#\(number)" : value
    }
}

extension AppStatusConfiguration {
    func hasEntry(dock: Bool) -> Bool {
        dock || hidesSystemIcon != true || icons.contains { $0.showsInMenuBar }
    }

    func canRemove(_ id: UUID, dock: Bool) -> Bool {
        hidesSystemIcon != true || (dock && dockID != id) ||
            icons.contains { $0.id != id && $0.showsInMenuBar }
    }

    func isDisplayed(_ icon: AppStatusIcon, dock: Bool) -> Bool {
        icon.showsInMenuBar || (dock && dockID == icon.id)
    }

    @discardableResult
    mutating func createIcon(copying source: AppStatusIcon? = nil, name: String? = nil,
                             bottom: AppStatusBottomSource = .none, sections: [PopupSection] = []) -> UUID? {
        guard nextNumber < Int.max - 1 else { return nil }
        let id = UUID()
        var item = AppStatusIcon(id: id, number: nextNumber, pointCount: source?.pointCount ?? 4,
                                 members: source?.members ?? [], bottomSource: source?.bottomSource ?? bottom)
        item.name = name.map { String($0.prefix(64)) }
        item.panelAppIDs = source?.panelMembers.map(\.id) ?? []
        item.panelSections = source?.panelSections ?? sections.map(\.rawValue)
        if let source {
            item.showsInMenuBar = false
            item.metrics = source.metrics
            item.priority = source.priority
            item.style = source.style
            item.showsTrack = source.showsTrack
            item.showsCenter = source.showsCenter
            item.iconSize = source.iconSize
            item.slotScales = source.slotScales
            item.centerSizePercentage = source.centerSizePercentage
            item.footerStrokePercentage = source.footerStrokePercentage
            item.showsMagnifiedPreview = source.showsMagnifiedPreview
            item.showsUnreadBadge = source.showsUnreadBadge
            item.unreadDotOnly = source.unreadDotOnly
            item.unreadDegreesPerItem = source.unreadDegreesPerItem
            item.panelOptions = source.panelOptions
            for index in item.members.indices { item.members[index].wantsFolding = false }
        }
        icons.append(item)
        nextNumber += 1
        return id
    }
}

extension AppStatusIcon {
    enum Part: CaseIterable {
        case appearance, colors, sources, layout, panelAppearance
    }

    /// A partial copy never takes the source identity, placement or local grants.
    mutating func copy(_ part: Part, from source: Self) {
        switch part {
        case .appearance:
            style = source.style
            showsTrack = source.showsTrack
            showsCenter = source.showsCenter
            iconSize = source.iconSize
            centerSizePercentage = source.centerSizePercentage
            slotScales = source.slotScales
            footerStrokePercentage = source.footerStrokePercentage
            showsMagnifiedPreview = source.showsMagnifiedPreview
            showsUnreadBadge = source.showsUnreadBadge
            unreadDotOnly = source.unreadDotOnly
            unreadDegreesPerItem = source.unreadDegreesPerItem
        case .colors:
            for index in members.indices {
                if let match = source.members.first(where: { $0.id == members[index].id }) {
                    members[index].colors = match.colors
                }
            }
        case .sources:
            let kept = panelMembers
            panelAppIDs = kept.map(\.id)
            metrics = source.metrics
            priority = source.priority
            bottomSource = source.bottomSource
            pointCount = source.pointCount
            let previous = members
            members = source.members.filter { $0.isIconSource || $0.readsBadge }.map { item in
                var copy = item
                copy.colors = previous.first { $0.id == item.id }?.colors ?? [:]
                copy.wantsFolding = false
                return copy
            }
            for var item in kept where !members.contains(where: { $0.id == item.id }) {
                item.position = nil
                item.additionalPositions = nil
                item.independentBadge = nil
                item.displacedFrom = nil
                members.append(item)
            }
        case .layout:
            let template = source.resolvedPanel
            updatePanel {
                $0.modules = template.modules
                $0.display = template.display
            }
        case .panelAppearance:
            let template = source.resolvedPanel
            updatePanel {
                $0.width = template.width
                $0.background = template.background
                $0.animation = template.animation
                $0.bold = template.bold
                $0.thickSliders = template.thickSliders
                $0.hover = template.hover
            }
        }
    }

    enum Reset: CaseIterable { case sizes, design, panel, all }

    mutating func reset(_ scope: Reset) {
        if scope == .sizes { resetScales(); return }
        if scope == .all || scope == .panel {
            panelAppIDs = scope == .panel ? members.filter(\.isIconSource).map(\.id) : []
            panelSections = []
            panelOptions = nil
            members.removeAll { !$0.isIconSource && !$0.readsBadge }
        }
        if scope == .all || scope == .design {
            let blank = Self(id: id, number: number, pointCount: 4, members: [])
            copy(.sources, from: blank)
            copy(.appearance, from: blank)
            for index in members.indices {
                members[index].colors = [:]
                members[index].signals = [.running]
            }
        }
    }
}
