import SwiftUI

/// Categories for the App Settings directory. All older section identifiers
/// remain addressable through search, internal navigation and deep links.
enum SettingsSidebarGroup: String, CaseIterable, Identifiable {
    case iconAndMenuBar
    case systemAndDevices
    case monitoringAndData
    case panelAndApp

    static let homeItems: [SettingsSidebarItem] = [.page(.appGroups), .page(.general), .page(.about)]

    static func homeItem(for section: SettingsView.Section) -> SettingsSidebarItem {
        homeItems.contains(.page(section)) ? .page(section) : .page(.general)
    }

    var directorySections: [SettingsView.Section] {
        switch self {
        case .iconAndMenuBar: return [.appIcon, .dock, .colors, .menuBarInstances, .menuBarGroups]
        case .systemAndDevices, .monitoringAndData: return items.map(\.section)
        case .panelAndApp: return [.popover]
        }
    }

    var id: String { rawValue }

    /// Folders that scroll above the pinned app-wide group, in sidebar order.
    static let scrollingGroups: [SettingsSidebarGroup] = [
        .iconAndMenuBar,
        .systemAndDevices,
    ]

    /// The panel and app-wide pages are a fixed footer list, not a collapsible
    /// folder: they stay at the bottom of the sidebar exactly as they did before
    /// the folder rework, so About never scrolls out of reach.
    static let pinnedGroup: SettingsSidebarGroup = .panelAndApp

    /// The pages shown under this folder, in sidebar order.
    var items: [SettingsSidebarItem] {
        switch self {
        case .iconAndMenuBar:
            return [
                .page(.appGroups),
                .page(.dock),
            ]
        case .systemAndDevices:
            return [
                .page(.battery),
                .page(.network),
                .page(.bluetooth),
                .page(.audio),
                .page(.brightness),
                .page(.keepAwake),
            ]
        case .monitoringAndData:
            return [.page(.monitor), .page(.collection)]
        case .panelAndApp:
            return [.page(.popover), .page(.general), .page(.about)]
        }
    }

    /// The folder that owns a page route.
    static func group(for section: SettingsView.Section) -> SettingsSidebarGroup {
        switch section {
        case .appIcon, .dock, .menuBarInstances, .menuBarGroups, .appGroups, .colors:
            return .iconAndMenuBar
        case .battery, .network, .bluetooth, .audio, .brightness, .keepAwake:
            return .systemAndDevices
        case .monitor, .collection:
            return .monitoringAndData
        case .popover, .general, .about:
            return .panelAndApp
        }
    }

    /// Folder title shown in the sidebar row.
    @MainActor
    func title(_ localization: Localization) -> String {
        switch self {
        case .iconAndMenuBar:   return localization.string(.settingsSidebarGroupIconAndMenuBar)
        case .systemAndDevices: return localization.string(.settingsSidebarGroupSystemAndDevices)
        case .monitoringAndData: return localization.string(.settingsSidebarGroupMonitoringAndData)
        case .panelAndApp:      return localization.string(.settingsSidebarGroupPanelAndApp)
        }
    }

    /// The mark the folder's coloured tile carries.
    var glyph: SettingsGlyph {
        switch self {
        case .iconAndMenuBar:   return .symbol("paintbrush.pointed.fill")
        case .systemAndDevices: return .symbol("laptopcomputer")
        case .monitoringAndData: return .symbol(SymbolFallback.name("gauge.with.dots.needle.bottom.50percent", "gauge"))
        case .panelAndApp:      return .symbol("rectangle.on.rectangle")
        }
    }

    /// One hue per folder, following the existing System-Settings-style palette.
    var tint: Color {
        switch self {
        case .iconAndMenuBar:   return .indigo
        case .systemAndDevices: return .blue
        case .monitoringAndData: return .teal
        case .panelAndApp:      return .purple
        }
    }
}

/// A selectable page entry inside a sidebar folder.
///
/// Every entry maps to one whole `SettingsView.Section`; the App Icon category
/// is a single page now that its four leaves live in a segmented editor. The
/// wrapper stays so a folder can list pages without exposing how the detail
/// column routes them.
enum SettingsSidebarItem: Hashable, Identifiable {
    case page(SettingsView.Section)

    var id: String {
        "page.\(section.rawValue)"
    }

    /// The page route the item selects.
    var section: SettingsView.Section {
        switch self {
        case .page(let section): return section
        }
    }

    /// The folder this item belongs to.
    var group: SettingsSidebarGroup {
        SettingsSidebarGroup.group(for: section)
    }

    @MainActor
    func title(_ localization: Localization) -> String {
        switch self {
        case .page(let section): return section.title(localization)
        }
    }
}
