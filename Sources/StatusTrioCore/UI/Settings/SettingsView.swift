import AppKit
import Combine
import SwiftUI

private struct OpenSettingsSectionKey: EnvironmentKey {
    static let defaultValue: @MainActor @Sendable (SettingsView.Section) -> Void = { _ in }
}

extension EnvironmentValues {
    var openSettingsSection: @MainActor @Sendable (SettingsView.Section) -> Void {
        get { self[OpenSettingsSectionKey.self] }
        set { self[OpenSettingsSectionKey.self] = newValue }
    }
}

/// Human-centered, multi-column settings window matching modern macOS standards.
struct SettingsView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Drives the restrained, unemphasized selection colour while the window is
    /// not key.
    @Environment(\.controlActiveState) private var controlActiveState
    @ObservedObject var store: SettingsStore
    /// A plain reference: the sections below observe the exact store slices
    /// they render, so a status publish does not invalidate the whole window.
    let statusStore: SystemStatusStore
    @ObservedObject var localization: Localization
    /// Drives the live centre-slot source in the previews. `nil` in tests and
    /// guides that do not carry the app's controller.
    var inputSourceController: InputSourceController? = nil
    var globalShortcutController: GlobalShortcutController? = nil
    var chargeToFullNow: ChargeToFullNowController? = nil
    /// Legacy macOS 13-15 charge limit.
    var legacyChargeLimit: LegacyChargeLimitController? = nil
    let onShowIconGuide: () -> Void
    /// Returns the tab the window controller wants to reveal, if any. The
    /// controller stores the request because the first presentation can post
    /// its notification before SwiftUI has subscribed.
    var consumePendingSection: () -> Section? = { nil }
    /// Returns the queued instance without clearing it, so the page that owns
    /// the id can consume it and the other instance page leaves it alone.
    var peekPendingMenuBarInstanceID: () -> UUID? = { nil }
    /// The instance to select when the menu-bar instances tab opens.
    var consumePendingMenuBarInstance: () -> UUID? = { nil }
    /// Snaps the Settings window back to its default size so responsive
    /// layouts can be checked at a known width.
    var onResetWindowSize: () -> Void = {}

    @StateObject private var navigation = SettingsNavigationModel()
    /// Live text of the sidebar search field. While it is non-empty the sidebar
    /// shows matching settings instead of the three home items.
    @State private var searchText = ""
    @State private var searchSession = SettingsSearchIndex.Session()
    /// Carries the sidebar search's deep-scroll target. The sidebar and the
    /// detail pages share it through the environment; each page scrolls only
    /// the anchors it owns.
    @StateObject private var searchReveal = SettingsSearchReveal()
    /// Kept above the category switch so leaving General does not discard undo or preview.
    @StateObject private var transferSession: SettingsTransferSession

    init(
        store: SettingsStore,
        statusStore: SystemStatusStore,
        localization: Localization,
        inputSourceController: InputSourceController? = nil,
        globalShortcutController: GlobalShortcutController? = nil,
        chargeToFullNow: ChargeToFullNowController? = nil,
        legacyChargeLimit: LegacyChargeLimitController? = nil,
        onShowIconGuide: @escaping () -> Void,
        consumePendingSection: @escaping () -> Section? = { nil },
        peekPendingMenuBarInstanceID: @escaping () -> UUID? = { nil },
        consumePendingMenuBarInstance: @escaping () -> UUID? = { nil },
        onResetWindowSize: @escaping () -> Void = {}
    ) {
        self.store = store
        self.statusStore = statusStore
        self.localization = localization
        self.inputSourceController = inputSourceController
        self.globalShortcutController = globalShortcutController
        self.chargeToFullNow = chargeToFullNow
        self.legacyChargeLimit = legacyChargeLimit
        self.onShowIconGuide = onShowIconGuide
        self.consumePendingSection = consumePendingSection
        self.peekPendingMenuBarInstanceID = peekPendingMenuBarInstanceID
        self.consumePendingMenuBarInstance = consumePendingMenuBarInstance
        self.onResetWindowSize = onResetWindowSize
        _transferSession = StateObject(wrappedValue: SettingsTransferSession(store: store, localization: localization))
    }
    /// The live system appearance, so the menu bar preview starts in the same
    /// light/dark mode as the real menu bar instead of always opening dark.
    @Environment(\.colorScheme) private var systemColorScheme
    /// `nil` means "follow the live system appearance". It only becomes a value
    /// after the user taps the preview card's dark/light toggle, so that manual
    /// choice overrides the system for the rest of the window's lifetime.
    @State private var previewOverrideIsDark: Bool?

    enum Section: String, CaseIterable, Identifiable {
        case appIcon
        case dock
        case battery
        case keepAwake
        case network
        case bluetooth
        case audio
        case brightness
        case monitor
        case collection
        case colors
        case popover
        case general
        case menuBarInstances
        case menuBarGroups
        case appGroups
        case about

        var id: String { rawValue }

        /// The mark the sidebar tile carries.
        ///
        /// Bluetooth has no SF Symbol on any release, so its tile draws the
        /// rune. Audio borrows the speaker the Audio page's own rows use, so
        /// the sidebar and the page it opens agree on one glyph.
        var glyph: SettingsGlyph {
            switch self {
            case .appIcon: return .symbol("macwindow.on.rectangle")
            case .dock: return .symbol("dock.rectangle")
            case .battery: return .symbol(SymbolFallback.name("battery.100percent", "battery.100"))
            case .keepAwake: return .symbol("square.grid.2x2.fill")
            case .network: return .symbol("wifi")
            case .bluetooth: return .bluetoothRune
            case .audio:   return .symbol("speaker.wave.3.fill")
            case .brightness: return .symbol(SymbolFallback.name("sun.max.fill", "sun.max"))
            case .monitor: return .symbol(SymbolFallback.name("gauge.with.dots.needle.bottom.50percent", "gauge"))
            case .collection: return .symbol(SymbolFallback.name("slider.horizontal.3", "gauge"))
            case .colors: return .symbol("paintpalette.fill")
            case .popover: return .symbol("list.bullet.rectangle")
            case .general: return .symbol("gearshape.fill")
            case .menuBarInstances: return .symbol("menubar.rectangle")
            case .appGroups: return .symbol("circle.hexagongrid")
            case .menuBarGroups: return .symbol("rectangle.3.group")
            case .about:   return .symbol("info.circle.fill")
            }
        }

        /// The tile colour for the coloured sidebar icon, matching the old
        /// System-Settings-style sidebar (one hue per category).
        var tint: Color {
            switch self {
            case .appIcon: return .indigo
            case .dock: return .blue
            case .battery: return .green
            case .keepAwake: return .indigo
            case .network: return .blue
            case .bluetooth: return .blue
            case .audio:   return .cyan
            case .brightness: return .orange
            case .monitor: return .teal
            case .collection: return .teal
            case .colors: return .pink
            case .popover: return .purple
            case .general: return .gray
            case .menuBarInstances: return .teal
            case .menuBarGroups, .appGroups: return .teal
            case .about:   return .orange
            }
        }

        @MainActor
        func title(_ localization: Localization) -> String {
            switch self {
            case .appIcon: return localization.string(.settingsTabAppIcon)
            case .dock: return localization.string(.settingsTabDock)
            case .battery: return localization.string(.settingsTabBattery)
            case .keepAwake: return localization.string(.settingsPopupOrderQuickActions)
            case .network: return localization.string(.settingsTabNetwork)
            case .bluetooth: return localization.string(.settingsTabBluetooth)
            case .audio:   return localization.string(.settingsTabAudio)
            case .brightness: return localization.string(.settingsTabBrightness)
            case .monitor: return localization.string(.settingsTabMonitor)
            case .collection: return localization.string(.settingsTabCollection)
            case .colors: return localization.string(.settingsTabColors)
            case .popover: return localization.string(.settingsTabPanel)
            case .general: return localization.string(.settingsPageGeneral)
            case .menuBarInstances: return localization.string(.settingsTabMenuBarInstances)
            case .appGroups: return localization.string(.appGroupsTitle)
            case .menuBarGroups: return localization.string(.settingsTabMenuBarGroups)
            case .about:   return localization.string(.settingsTabAbout)
            }
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: Self.sidebarWidth)
                .background(SidebarMaterial())

            Divider()

            detail
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .environmentObject(localization)
        .environment(\.openSettingsSection, { section in select(.page(section)) })
        .environment(\.settingsSearchReveal, searchReveal.current)
        .onAppear { applyRequestedSectionIfAvailable() }
        .onReceive(NotificationCenter.default.publisher(for: .settingsSelectSection)) { _ in
            applyRequestedSectionIfAvailable()
        }
    }

    static func aggregationIdentity(for request: SettingsSearchRevealRequest) -> Int? {
        request.target == nil ? request.token : nil
    }

    private func applyRequestedSectionIfAvailable() {
        guard let section = consumePendingSection() else { return }
        // A window-controller route (including a ring-instance deep link) owns
        // the destination; a stale sidebar-search target must not reselect the
        // main icon after the instance page appears.
        searchText = ""
        searchReveal.clear()
        withAnimation(reduceMotion ? nil : .easeInOut(duration: SettingsSidebarMetrics.expandAnimationDuration)) {
            navigation.apply(section: section)
        }
    }

    /// Explicit navigation leaves search mode and clears the previous anchor.
    private func select(_ item: SettingsSidebarItem) {
        searchText = ""
        searchReveal.clear()
        withAnimation(reduceMotion ? nil : .easeInOut(duration: SettingsSidebarMetrics.expandAnimationDuration)) {
            navigation.select(item)
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(spacing: 0) {
            // Breathing space below the traffic lights stays fixed; only the
            // functional content below it scrolls.
            Color.clear.frame(height: SettingsSidebarMetrics.topInset)

            searchField
                .padding(.horizontal, SettingsSidebarMetrics.horizontalPadding)
                .padding(.bottom, SettingsSidebarMetrics.searchFieldBottomPadding)

            if isSearching {
                searchResultsList
            } else {
                VStack(spacing: SettingsSidebarMetrics.categoryGroupSpacing) {
                    ForEach(SettingsSidebarGroup.homeItems) { item in
                        homeRow(item)
                    }
                }
                .padding(.horizontal, SettingsSidebarMetrics.horizontalPadding)
                Spacer(minLength: 0)
            }
        }
    }

    // MARK: - Search

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var searchResults: [SettingsSearchIndex.Result] {
        searchSession.search(
            searchText,
            language: localization.resolvedLanguage,
            localize: { localization.string($0) },
            pageTitle: { $0.title(localization) }
        )
    }

    private var searchField: some View {
        SettingsSearchField(
            text: $searchText,
            placeholder: localization.string(.settingsSearchPlaceholder)
        )
        .frame(height: SettingsSidebarMetrics.searchFieldHeight)
        .accessibilityLabel(localization.string(.settingsSearchPlaceholder))
    }

    @ViewBuilder
    private var searchResultsList: some View {
        let results = searchResults
        let icons = SettingsSearchIndex.matchingIcons(
            store.appStatusGroups.icons, query: searchText, localize: { localization.string($0) }
        )
        let pageResults = results.filter { $0.entry == nil }
        let settingResults = results.filter { $0.entry != nil }

        ScrollView(.vertical, showsIndicators: true) {
            LazyVStack(alignment: .leading, spacing: 2) {
                if !icons.isEmpty {
                    searchGroupHeader(localization.string(.appGroupsTitle))
                    ForEach(icons) { icon in
                        Button {
                            let module = SettingsSearchIndex.matchingModule(icon, query: searchText) { localization.string($0) }
                            searchReveal.post("appGroups.icon.\(icon.id.uuidString)" + (module.map { ".\($0)" } ?? ""))
                            navigation.apply(section: .appGroups)
                        } label: {
                            Text(icon.name == nil ? icon.displayName : "#\(icon.number) · \(icon.displayName)")
                                .frame(maxWidth: .infinity, minHeight: SettingsSidebarMetrics.searchResultRowHeight, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                if results.isEmpty && icons.isEmpty {
                    Text(localization.string(.settingsSearchNoResults))
                        .font(.system(size: SettingsSidebarMetrics.searchResultTitleFontSize))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.top, 12)
                } else {
                    if results.first?.entry == nil {
                        searchResultGroup(.settingsSearchPagesHeader, results: pageResults)
                        searchResultGroup(.settingsSearchSettingsHeader, results: settingResults)
                    } else {
                        searchResultGroup(.settingsSearchSettingsHeader, results: settingResults)
                        searchResultGroup(.settingsSearchPagesHeader, results: pageResults)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, SettingsSidebarMetrics.horizontalPadding)
            .padding(.bottom, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private func searchResultGroup(
        _ title: LocalizationKey,
        results: [SettingsSearchIndex.Result]
    ) -> some View {
        if !results.isEmpty {
            searchGroupHeader(localization.string(title))
            ForEach(results) { result in
                searchResultRow(result)
            }
        }
    }

    private func searchGroupHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(
                size: SettingsSidebarMetrics.searchGroupHeaderFontSize,
                weight: .semibold
            ))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.top, 10)
            .padding(.bottom, 2)
    }

    @ViewBuilder
    private func searchResultRow(_ result: SettingsSearchIndex.Result) -> some View {
        let isSelected = navigation.selectedSection == result.section

        return Button {
            selectSearchResult(result)
        } label: {
            HStack(spacing: SettingsSidebarMetrics.iconTextSpacing) {
                if let entry = result.entry {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(localization.string(entry.title))
                            .font(.system(size: SettingsSidebarMetrics.searchResultTitleFontSize))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        HStack(spacing: 4) {
                            if entry.isGroup {
                                Text(localization.string(.settingsSearchGroupBadge))
                                    .font(.system(
                                        size: SettingsSidebarMetrics.searchResultBreadcrumbFontSize,
                                        weight: .semibold
                                    ))
                                    .foregroundStyle(.tertiary)
                            }
                            Text(result.section.title(localization))
                                .font(.system(
                                    size: SettingsSidebarMetrics.searchResultBreadcrumbFontSize
                                ))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        if let prerequisite = entry.prerequisite {
                            Text(localization.format(
                                .settingsSearchPrerequisite,
                                localization.string(prerequisite.parent),
                                localization.string(prerequisite.option)
                            ))
                            .font(.system(size: SettingsSidebarMetrics.searchResultBreadcrumbFontSize))
                            .foregroundStyle(.tertiary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 4)
                } else {
                    SettingsIcon(
                        glyph: result.section.glyph,
                        tint: result.section.tint,
                        size: SettingsSidebarMetrics.tileSize
                    )
                    Text(result.section.title(localization))
                        .font(.system(
                            size: SettingsSidebarMetrics.searchResultTitleFontSize,
                            weight: .medium
                        ))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .frame(minHeight: SettingsSidebarMetrics.searchResultRowHeight)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(
                    cornerRadius: SettingsSidebarMetrics.pageRowCornerRadius,
                    style: .continuous
                )
                .fill(isSelected ? selectionFill : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .help(result.entry.map { localization.string($0.title) }
            ?? result.section.title(localization))
    }

    private func selectSearchResult(_ result: SettingsSearchIndex.Result) {
        // Deep-scroll to the setting's group/segment on its page. The page
        // reads this through the shared environment model, so the section
        // change and the scroll land in the same commit.
        searchReveal.post(result.entry?.reveal, mainIcon: result.entry?.mainIcon)
        // Keep the query and the result list visible, like System Settings:
        // selecting one result only changes the detail page, so the user can
        // step through the other matches without retyping.
        withAnimation(reduceMotion ? nil : .easeInOut(duration: SettingsSidebarMetrics.expandAnimationDuration)) {
            navigation.apply(section: result.section)
        }
    }

    /// A key window uses a light accent wash; a background window uses the
    /// system's unemphasized selection colour so no saturated accent lingers.
    private var selectionFill: Color {
        controlActiveState == .inactive
            ? Color(nsColor: .unemphasizedSelectedContentBackgroundColor)
            : Color.accentColor.opacity(SettingsSidebarMetrics.activeSelectionOpacity)
    }

    private func homeRow(_ item: SettingsSidebarItem) -> some View {
        let section = item.section
        let isSelected = SettingsSidebarGroup.homeItem(for: navigation.selectedSection) == item
        let isAbout = item == .page(.about)

        return Button {
            select(item)
        } label: {
            HStack(alignment: .center, spacing: SettingsSidebarMetrics.iconTextSpacing) {
                SettingsIcon(
                    glyph: section.glyph,
                    tint: section.tint,
                    size: SettingsSidebarMetrics.tileSize
                )

                Text(item.title(localization))
                    .font(.system(
                        size: SettingsSidebarMetrics.categoryFontSize,
                        weight: isSelected ? .medium : .regular
                    ))
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)

                Spacer(minLength: 8)

                if isAbout {
                    Text("v\(AppMetadata.versionShortString)")
                        .font(.system(
                            size: SettingsSidebarMetrics.aboutVersionFontSize,
                            weight: .regular,
                            design: .rounded
                        ))
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .padding(.horizontal, SettingsSidebarMetrics.rowHorizontalPadding)
            .frame(height: SettingsSidebarMetrics.categoryRowHeight)
            .background(
                RoundedRectangle(
                    cornerRadius: SettingsSidebarMetrics.categoryCornerRadius,
                    style: .continuous
                )
                .fill(isSelected ? selectionFill : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        // The About row shows only the short version so it cannot wrap or
        // truncate; the full identity stays in the tooltip and the About pane.
        .help(
            isAbout
                ? DevelopmentBuildPresentation.aboutSidebarDetail(
                    version: AppMetadata.versionDisplayString,
                    codename: AppMetadata.developmentCodename
                )
                : item.title(localization)
        )
        // Stable scroll target for `ScrollViewReader`.
        .id(item)
    }

    // MARK: - Menu bar preview appearance

    /// `true` when the preview should draw the dark menu bar backdrop. It follows
    /// the live system appearance until the user taps the card's toggle, so the
    /// preview opens in the same light/dark mode as the real menu bar (#290).
    private var previewIsDark: Bool {
        Self.previewIsDark(override: previewOverrideIsDark, systemColorScheme: systemColorScheme)
    }

    /// Resolves the preview backdrop: a manual override wins, otherwise the live
    /// system appearance decides. Kept as a static so it can be tested without a
    /// live window.
    static func previewIsDark(override: Bool?, systemColorScheme: ColorScheme) -> Bool {
        override ?? (systemColorScheme == .dark)
    }

    /// Binding for the section panes: a manual toggle is remembered for this
    /// window, while an untouched preview keeps tracking the system appearance.
    private var previewIsDarkBinding: Binding<Bool> {
        Binding(
            get: { previewIsDark },
            set: { previewOverrideIsDark = $0 }
        )
    }

    // MARK: - Detail

    @ViewBuilder
    private var detail: some View {
        switch navigation.selectedSection {
        case .appIcon:
            AppIconSectionView(
                store: store,
                statusStore: statusStore,
                inputSourceController: inputSourceController,
                previewIsDark: previewIsDarkBinding,
                onShowIconGuide: onShowIconGuide,
                peekPendingMenuBarInstanceID: peekPendingMenuBarInstanceID,
                consumePendingMenuBarInstance: consumePendingMenuBarInstance
            )
        case .dock:
            DockSectionView(
                store: store,
                statusStore: statusStore
            )
        case .battery:
            BatterySectionView(
                store: store,
                statusStore: statusStore,
                previewIsDark: previewIsDarkBinding,
                chargeToFullNow: chargeToFullNow,
                legacyChargeLimit: legacyChargeLimit
            )
        case .keepAwake:
            QuickActionsSectionView(store: store)
        case .network:
            NetworkSectionView(
                store: store,
                statusStore: statusStore,
                inputSourceController: inputSourceController,
                previewIsDark: previewIsDarkBinding
            )
        case .bluetooth:
            BluetoothSectionView(
                store: store,
                statusStore: statusStore,
                bluetoothDevices: statusStore.bluetoothDevices,
                appleDeviceDiscovery: statusStore.appleDeviceDiscovery,
                previewIsDark: previewIsDarkBinding
            )
        case .audio:
            AudioSectionView(
                store: store,
                statusStore: statusStore,
                previewIsDark: previewIsDarkBinding
            )
        case .brightness:
            BrightnessSectionView(store: store, statusStore: statusStore)
        case .monitor:
            HardwareMonitorSectionView(store: store)
        case .collection:
            CollectionSettingsSectionView(
                store: store,
                statusStore: statusStore,
                hardware: statusStore.hardwareMetrics
            )
        case .colors:
            ColorsSectionView(
                store: store,
                statusStore: statusStore,
                previewIsDark: previewIsDarkBinding
            )
        case .popover:
            PopoverSectionView(store: store, statusStore: statusStore)
        case .general:
            GeneralSectionView(
                store: store,
                localization: localization,
                globalShortcutController: globalShortcutController,
                statusStore: statusStore,
                chargeToFullNow: chargeToFullNow,
                transferSession: transferSession,
                onResetWindowSize: onResetWindowSize
            )
        case .menuBarInstances:
            MenuBarInstancesSectionView(
                store: store,
                statusStore: statusStore,
                localization: localization,
                previewIsDark: previewIsDarkBinding,
                peekPendingMenuBarInstanceID: peekPendingMenuBarInstanceID,
                consumePendingMenuBarInstance: consumePendingMenuBarInstance
            )
        case .appGroups:
            AppGroupsSettings(
                store: store,
                runtime: store.appStatusRuntime,
                localization: localization,
                statusStore: statusStore,
                inputSourceController: inputSourceController,
                previewIsDark: previewIsDarkBinding,
                onShowIconGuide: onShowIconGuide
            )
            // Explicit home requests must leave an editor even when the
            // selected section is already App Groups. Targeted searches keep it.
            .id(Self.aggregationIdentity(for: searchReveal.current))
        case .menuBarGroups:
            MenuBarGroupsSectionView(
                store: store,
                statusStore: statusStore,
                localization: localization
            )
        case .about:
            AboutSectionView()
        }
    }

    static let sidebarWidth: CGFloat = 196
    /// Default content size the first time the window opens. Once the user has
    /// resized or moved it, the window restores its saved frame instead (#304).
    static let width: CGFloat = 1000
    /// Tall enough for the full sidebar to be visible without scrolling on a
    /// normal display. Short screens clamp to their visible area.
    static let height: CGFloat = 664

    /// First-open content size. The saved frame still wins on later launches.
    static func defaultContentSize(for visibleFrame: NSRect?) -> NSSize {
        guard let visibleFrame else { return NSSize(width: width, height: height) }
        let availableHeight = max(minimumHeight, visibleFrame.height - 80)
        return NSSize(width: max(minimumWidth, width), height: min(height, availableHeight))
    }
    /// Minimum content size the window is raised to whenever it opens: a saved
    /// frame smaller than this is grown to it.
    ///
    /// Width leaves the detail column at its comfortable two-column editor
    /// size. The menu-bar instance list is never hidden at narrower widths: it
    /// gives up width first and the editor keeps its usable minimum. Height
    /// keeps the tallest settings page usable; pages still scroll vertically on
    /// shorter screens. Growing past this (zoom, full screen, manual resizing)
    /// stays free (#304). A live drag may shrink below this to
    /// `dragMinimumWidth`; the next open raises it back.
    static let minimumWidth: CGFloat = 1000
    /// Smallest width the user can drag the window down to during a live
    /// resize. Opening the window still raises anything below `minimumWidth`
    /// back to 1000; this lower floor only applies while dragging.
    static let dragMinimumWidth: CGFloat = 900
    static let minimumHeight: CGFloat = 650
}
