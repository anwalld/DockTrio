import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension AppCondition {
    var titleKey: LocalizationKey {
        switch self {
        case .active: .appGroupsRunning
        case .stopped: .appGroupsStopped
        case .idle: .hardwareDetailIdle
        case .unknown: .hardwareDetailUnavailable
        case .error: .appGroupsError
        case .busy: .appGroupsBusy
        case .attention: .appGroupsAttention
        case .completed: .appGroupsDone
        case .tunnel: .appGroupsRunning
        }
    }

    @MainActor func title(_ localization: Localization) -> String {
        self == .tunnel ? "Clash Verge TUN" : localization.string(titleKey)
    }
}

/// Scoped to a lazy picker row. A disappearing row cancels queued work and
/// releases its image. Bound members reuse the runtime's revision-checked image.
@MainActor
private struct AppStatusPickerGlyph: View {
    let app: DiscoveredApp
    let runtime: AppStatusRuntime
    @State private var loaded: AppStatusArtwork?

    var body: some View {
        AppStatusMemberGlyph(row: nil, artwork: runtime.artwork[app.id] ?? loaded, size: SettingsMetrics.iconSize)
            .task(id: app) {
                loaded = nil
                guard runtime.artwork[app.id] == nil else { return }
                let images = await runtime.artworkSource.load([app])
                guard !Task.isCancelled else { return }
                loaded = images[app.id]
            }
            .onDisappear { loaded = nil }
    }
}

private extension AppCapability {
    var title: LocalizationKey {
        switch self {
        case .available: .appGroupsAvailable
        case .permissionRequired: .appGroupsPermission
        case .unsupported: .appGroupsUnsupported
        }
    }
}

extension AppSignal {
    var title: LocalizationKey {
        switch self {
        case .running: .appGroupsProcess
        case .connection: .iconPreviewNetworkConnectionState
        case .messages: .appGroupsMessages
        case .task: .appGroupsTasks
        case .media: .appGroupsMedia
        case .value: .appGroupsValue
        }
    }
}

@MainActor
struct AppGroupsSettings: View {
    @ObservedObject var store: SettingsStore
    @ObservedObject var runtime: AppStatusRuntime
    @ObservedObject var localization: Localization
    var statusStore: SystemStatusStore? = nil
    var inputSourceController: InputSourceController? = nil
    var previewIsDark: Binding<Bool>? = nil
    var onShowIconGuide: () -> Void = {}

    @Environment(\.settingsSearchReveal) private var revealRequest
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var scheme
    @State private var fallbackDarkPreview: Bool?
    @State private var pageReveal = SettingsSearchRevealRequest(target: nil, token: 0)
    @State private var selectedIconID: UUID?
    @State private var selectedTrioTarget: IconInstanceRowID?
    @State private var pending: Pending?
    @State private var expanded: String?
    @State private var listOnly = false
    @State private var showCreatePicker = false
    @State private var showCreateCardPicker = false
    @State private var showMemberPicker = false
    @State private var menuBarPreviewOrder: [String] = []
    @State private var draggingPreviewKey: String?

    private struct Pending: Identifiable {
        let id = UUID()
        let action: String
        let message: String
        let original: AppStatusConfiguration
        let next: AppStatusConfiguration
    }

    private var isDarkPreview: Bool {
        previewIsDark?.wrappedValue ?? fallbackDarkPreview ?? (scheme == .dark)
    }

    private var isDarkPreviewBinding: Binding<Bool> {
        if let previewIsDark {
            return previewIsDark
        }
        return Binding(
            get: { fallbackDarkPreview ?? (scheme == .dark) },
            set: { fallbackDarkPreview = $0 }
        )
    }

    private var selectedIcon: AppStatusIcon? {
        guard let id = selectedIconID else { return nil }
        return store.appStatusGroups.icons.first { $0.id == id }
    }

    private var searchAppsPlaceholder: String {
        switch localization.resolvedLanguage {
        case .simplifiedChinese: return "搜索应用名称或 Bundle ID"
        case .traditionalChinese: return "搜尋應用程式名稱或 Bundle ID"
        case .japanese: return "アプリ名または Bundle ID を検索"
        case .korean: return "앱 이름 또는 Bundle ID 검색"
        default: return "Search app name or Bundle ID"
        }
    }

    private var ringInstances: [MenuBarInstance] {
        store.menuBarInstances.instances.filter { $0.isDockTrioSupportedRing }
    }

    private enum MenuBarPreviewEntry: Identifiable {
        case main
        case ring(MenuBarInstance)
        case appGroup(AppStatusIcon)

        var id: String { storageKey }

        var storageKey: String {
            switch self {
            case .main: return "main"
            case .ring(let instance): return "ring:\(instance.id.uuidString)"
            case .appGroup(let icon): return "group:\(icon.id.uuidString)"
            }
        }

        var autosaveName: String {
            switch self {
            case .main: return StatusItemPlacement.mainStatusItemAutosaveName
            case .ring(let instance): return "statusTrio.menuBarInstance.\(instance.id.uuidString)"
            case .appGroup(let icon): return "statusTrio.appStatus.\(icon.id.uuidString)"
            }
        }
    }

    private var orderedPreviewEntries: [MenuBarPreviewEntry] {
        let enabledRings = ringInstances.filter(\.isEnabled).map(MenuBarPreviewEntry.ring)
        let groups = store.appStatusGroups.icons.map(MenuBarPreviewEntry.appGroup)
        let all: [MenuBarPreviewEntry] = enabledRings + groups + [.main]
        let saved = menuBarPreviewOrder.isEmpty
            ? StatusItemPlacement.loadPreviewOrder(defaults: store.defaults)
            : menuBarPreviewOrder
        guard !saved.isEmpty else { return all }
        let orderIndex = Dictionary(uniqueKeysWithValues: saved.enumerated().map { ($1, $0) })
        return all.enumerated().sorted { lhs, rhs in
            let lRank = orderIndex[lhs.element.storageKey] ?? (saved.count + lhs.offset)
            let rRank = orderIndex[rhs.element.storageKey] ?? (saved.count + rhs.offset)
            return lRank < rRank
        }.map(\.element)
    }

    private func commitPreviewOrder(_ keys: [String]) {
        menuBarPreviewOrder = keys
        StatusItemPlacement.savePreviewOrder(keys, defaults: store.defaults)
        let entries = orderedPreviewEntries
        StatusItemPlacement.applyMenuBarOrder(
            autosaveNamesLeftToRight: entries.map(\.autosaveName),
            defaults: store.defaults
        )
    }

    private func movePreviewEntry(_ key: String, delta: Int) {
        var keys = orderedPreviewEntries.map(\.storageKey)
        guard let index = keys.firstIndex(of: key) else { return }
        let target = index + delta
        guard keys.indices.contains(target) else { return }
        withAnimation(.easeInOut(duration: 0.16)) {
            keys.swapAt(index, target)
            commitPreviewOrder(keys)
        }
    }

    private struct PreviewDropDelegate: DropDelegate {
        let targetKey: String
        let currentKeys: () -> [String]
        @Binding var draggingKey: String?
        let onCommit: ([String]) -> Void

        func dropEntered(info: DropInfo) {
            guard let draggingKey, draggingKey != targetKey else { return }
            var keys = currentKeys()
            guard let from = keys.firstIndex(of: draggingKey),
                  let to = keys.firstIndex(of: targetKey) else { return }
            withAnimation(.easeInOut(duration: 0.14)) {
                let item = keys.remove(at: from)
                keys.insert(item, at: to)
                onCommit(keys)
            }
        }

        func performDrop(info: DropInfo) -> Bool {
            draggingKey = nil
            return true
        }

        func dropUpdated(info: DropInfo) -> DropProposal? {
            DropProposal(operation: .move)
        }
    }

    var body: some View {
        Group {
            if let trioTarget = selectedTrioTarget, let statusStore {
                IconInstancesSectionView(
                    store: store,
                    statusStore: statusStore,
                    localization: localization,
                    previewIsDark: isDarkPreviewBinding,
                    onShowIconGuide: onShowIconGuide,
                    inputSourceController: inputSourceController,
                    initialSelection: trioTarget,
                    onBack: {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            selectedTrioTarget = nil
                        }
                    }
                )
            } else {
                SettingsPage(pinnedHeader: {
                    pinnedMenuBarPreview
                }) {
                    if let icon = selectedIcon {
                        detailContent(for: icon)
                    } else {
                        overviewContent
                    }
                }
            }
        }
        .environment(\.settingsSearchReveal, pageReveal)
        .onAppear {
            menuBarPreviewOrder = StatusItemPlacement.loadPreviewOrder(defaults: store.defaults)
            revealSetting()
        }
        .onChange(of: revealRequest.token) { _ in revealSetting() }
        .onChange(of: store.appStatusGroups.icons.map(\.id)) { ids in
            if let current = selectedIconID, !ids.contains(current) {
                selectedIconID = nil
            }
        }
        .onChange(of: store.menuBarInstances.instances.map(\.id)) { ids in
            if case .instance(let id) = selectedTrioTarget, !ids.contains(id) {
                selectedTrioTarget = nil
            }
        }
        .alert(item: $pending) { item in
            Alert(
                title: Text(item.action),
                message: Text(item.message),
                primaryButton: .default(Text(item.action)) {
                    if store.appStatusGroups == item.original {
                        store.setAppStatusGroups(item.next)
                    }
                },
                secondaryButton: .cancel(Text(localization.string(.settingsTransferCancel)))
            )
        }
    }

    private func revealSetting() {
        guard let target = revealRequest.target, target.hasPrefix("appGroups.") else { return }
        let anchor = Self.revealAnchor(target, hasIcons: !store.appStatusGroups.icons.isEmpty)
        if ["appGroups.new", "appGroups.clear", "appGroups.dock"].contains(anchor) {
            selectedIconID = nil
        } else if selectedIcon == nil {
            selectedIconID = store.appStatusGroups.icons.first?.id
        }
        // Deliver the request to SettingsPage together with the newly mounted rows.
        var request = revealRequest
        request.target = anchor
        pageReveal = request
    }

    static func revealAnchor(_ target: String, hasIcons: Bool) -> String {
        hasIcons || target == "appGroups.dock" ? target : "appGroups.new"
    }

    // MARK: - Pinned Unified Menu-Bar Preview (All Active Icons + Reorder + Click to Edit)

    private var pinnedMenuBarPreview: some View {
        let appearance = MenuBarPreviewBackdrop.appearance(isDarkBackground: isDarkPreview) ?? .currentDrawing()
        let scale = displayScale
        let fgColor: Color = isDarkPreview ? .white : .black
        let entries = orderedPreviewEntries

        return VStack(spacing: 5) {
            ZStack {
                MenuBarPreviewBackdrop(isDarkBackground: isDarkPreview, cornerRadius: SettingsMetrics.cardCorner)
                    .overlay(
                        RoundedRectangle(cornerRadius: SettingsMetrics.cardCorner, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                    )

                HStack(spacing: 12) {
                    PreviewAppearanceToggle(
                        isDarkBackground: isDarkPreviewBinding,
                        localization: localization
                    )

                    Spacer(minLength: 8)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                                previewEntryTile(
                                    entry: entry,
                                    index: index,
                                    total: entries.count,
                                    appearance: appearance,
                                    scale: scale,
                                    fgColor: fgColor
                                )
                                .onDrag {
                                    draggingPreviewKey = entry.storageKey
                                    return NSItemProvider(object: entry.storageKey as NSString)
                                }
                                .onDrop(
                                    of: [UTType.text],
                                    delegate: PreviewDropDelegate(
                                        targetKey: entry.storageKey,
                                        currentKeys: { orderedPreviewEntries.map(\.storageKey) },
                                        draggingKey: $draggingPreviewKey,
                                        onCommit: { commitPreviewOrder($0) }
                                    )
                                )
                            }
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .frame(minHeight: 58)

            if entries.count > 1 {
                Text(
                    localization.resolvedLanguage == .simplifiedChinese
                        ? "总体预览 · 点击图标直接编辑，拖动或点 ‹ › 调整菜单栏顺序"
                        : "Unified preview · Click any icon to edit, drag or use ‹ › to reorder"
                )
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func previewEntryTile(
        entry: MenuBarPreviewEntry,
        index: Int,
        total: Int,
        appearance: NSAppearance,
        scale: CGFloat,
        fgColor: Color
    ) -> some View {
        let isCurrent: Bool = {
            switch entry {
            case .main: return selectedTrioTarget == .main
            case .ring(let instance): return selectedTrioTarget == .instance(instance.id)
            case .appGroup(let icon): return selectedIconID == icon.id
            }
        }()

        let title: String = {
            switch entry {
            case .main:
                return "\(localization.string(.menuBarGroupsMainIcon)) · \(Int(store.iconSize.rounded()))pt"
            case .ring(let instance):
                let name = MenuBarInstanceNaming.displayName(for: instance, localization: localization)
                let pt = Int((instance.content.ring?.appearance?.iconSize ?? store.iconSize).rounded())
                return "\(name) · \(pt)pt"
            case .appGroup(let icon):
                let pt = Int(icon.resolvedIconSize(defaultSize: store.iconSize).rounded())
                return "#\(icon.number) · \(pt)pt"
            }
        }()

        let image: NSImage? = {
            switch entry {
            case .main:
                return trioMainIconPreviewImage(appearance: appearance, scale: scale)
            case .ring(let instance):
                return ringInstancePreviewImage(instance, appearance: appearance, scale: scale, pointSize: nil)
            case .appGroup(let icon):
                let output = runtime.presentations.first { $0.id == icon.id }
                let targetSize = icon.resolvedIconSize(defaultSize: store.iconSize)
                let scene = output?.scene ?? fallbackScene(for: icon)
                return StatusIconRenderer.aggregateMenuBarImage(
                    scene: scene,
                    height: targetSize,
                    scale: scale,
                    appearance: appearance
                )
            }
        }()

        let dimmed: Bool = {
            if case .appGroup(let icon) = entry {
                return runtime.presentations.first { $0.id == icon.id }?.available == false
            }
            return false
        }()

        VStack(spacing: 3) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    switch entry {
                    case .main:
                        selectedIconID = nil
                        selectedTrioTarget = .main
                    case .ring(let instance):
                        selectedIconID = nil
                        selectedTrioTarget = .instance(instance.id)
                    case .appGroup(let icon):
                        selectedTrioTarget = nil
                        selectedIconID = icon.id
                    }
                }
            } label: {
                VStack(spacing: 2) {
                    if let image {
                        Image(nsImage: image)
                            .interpolation(.high)
                            .opacity(dimmed ? 0.45 : 1.0)
                    }
                    Text(title)
                        .font(.system(size: 9.5, weight: isCurrent ? .semibold : .regular, design: .monospaced))
                        .foregroundStyle(fgColor.opacity(isCurrent ? 0.92 : 0.68))
                        .lineLimit(1)
                }
            }
            .buttonStyle(.plain)

            if total > 1 {
                HStack(spacing: 6) {
                    Button {
                        movePreviewEntry(entry.storageKey, delta: -1)
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(fgColor.opacity(index > 0 ? 0.72 : 0.22))
                            .frame(width: 14, height: 12)
                    }
                    .buttonStyle(.plain)
                    .disabled(index == 0)

                    Button {
                        movePreviewEntry(entry.storageKey, delta: 1)
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(fgColor.opacity(index < total - 1 ? 0.72 : 0.22))
                            .frame(width: 14, height: 12)
                    }
                    .buttonStyle(.plain)
                    .disabled(index == total - 1)
                }
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isCurrent ? Color.accentColor.opacity(isDarkPreview ? 0.28 : 0.16) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(isCurrent ? Color.accentColor.opacity(0.85) : Color.clear, lineWidth: 1)
        )
        .help(title)
    }

    private func trioMainIconPreviewImage(appearance: NSAppearance, scale: CGFloat) -> NSImage? {
        let baseStatus: MenuBarStatus
        if let statusStore {
            let raw = MenuBarStatus(snapshot: statusStore.snapshot)
            let scalar = raw.volume.scalar ?? 0
            baseStatus = MenuBarStatus(
                battery: raw.battery,
                wifi: raw.wifi,
                connection: raw.connection,
                volume: MenuBarVolumeStatus(
                    scalar: scalar > 0 && !raw.volume.isMuted ? scalar : 0.75,
                    isMuted: false,
                    deviceName: raw.volume.deviceName
                )
            )
        } else {
            baseStatus = .placeholder
        }
        let scene = IconPreviewScene.make(
            status: baseStatus,
            configuration: IconPresentationConfiguration(
                battery: store.batteryIconOptions,
                connection: store.connectionIconOptions,
                volume: VolumeIconOptions(
                    displayStyle: store.effectiveBottomIndicatorStyle,
                    ringStrokeScale: store.ringStrokeStyle.scale
                ),
                bluetooth: store.bluetoothAudioIconOptions,
                iconShape: store.ringShape
            ),
            bottomIndicatorSource: store.bottomIndicatorSource
        )
        return StatusIconRenderer.menuBarImage(
            scene: scene,
            size: CGFloat(store.iconSize),
            scale: scale,
            appearance: appearance
        )
    }

    private func fallbackScene(for icon: AppStatusIcon) -> IconSceneState {
        IconPresentationMapper.aggregate(
            icon: icon,
            rows: [],
            badge: .none,
            activity: .unavailable(reason: .unsupportedOrMissingState)
        )
    }

    // MARK: - Overview

    @ViewBuilder
    private var overviewContent: some View {
        SettingsGroup(localization.string(.appGroupsTitle)) {
            SettingsRow(
                "plus.circle.fill",
                tint: .accentColor,
                title: localization.string(.appGroupsNew)
            ) {
                Picker("", selection: $listOnly) {
                    Text(localization.string(.menuBarEditorCenter)).tag(false)
                    Text(localization.string(.appGroupsList)).tag(true)
                }
                .labelsHidden()
                .frame(width: SettingsMetrics.compactMenuPickerWidth)

                searchableAddButton(targetIcon: nil, isPresented: $showCreatePicker)
            }
            .settingsRowAnchor("appGroups.new")
            .id("appGroups.new")
            SettingsDivider()
            SettingsRow(
                "dock.rectangle",
                tint: .teal,
                title: localization.string(.settingsTabDock)
            ) {
                Picker("", selection: Binding(
                    get: { store.appStatusGroups.dockID },
                    set: { id in edit { $0.dockID = id } }
                )) {
                    Text(localization.string(.menuBarGroupsMainIcon)).tag(UUID?.none)
                    ForEach(store.appStatusGroups.icons) { icon in
                        Text("#\(icon.number)").tag(Optional(icon.id))
                    }
                }
                .labelsHidden()
                .frame(width: SettingsMetrics.menuPickerWidth)
            }
            .settingsRowAnchor("appGroups.dock")
            .id("appGroups.dock")
            if !store.appStatusGroups.icons.isEmpty {
                SettingsDivider()
                SettingsRow(
                    "app.badge",
                    tint: .red,
                    title: localization.string(.appGroupsClearAll)
                ) {
                    Button(localization.string(.appGroupsClear)) {
                        runtime.clear()
                    }
                    .disabled(!runtime.presentations.contains { $0.hasActiveUnread })
                }
                .settingsRowAnchor("appGroups.clear")
                .id("appGroups.clear")
            }
            SettingsDivider()
            SettingsHintRow(text: localization.string(.appGroupsHint))
        }

        // Keep previews readable at the minimum settings window width.
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(localization.string(.menuBarEditorPreview))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if !store.appStatusGroups.icons.isEmpty {
                    Text("\(store.appStatusGroups.icons.count)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 2)

            let columns = [
                GridItem(.adaptive(minimum: 240), spacing: 16),
            ]
            LazyVGrid(columns: columns, spacing: 16) {
                mainIconOverviewCard

                ForEach(ringInstances) { instance in
                    ringInstanceOverviewCard(instance)
                }

                ForEach(store.appStatusGroups.icons) { icon in
                    let output = runtime.presentations.first { $0.id == icon.id }
                    AppGroupOverviewCard(
                        icon: icon,
                        output: output,
                        defaultIconSize: store.iconSize,
                        isDockTarget: store.appStatusGroups.dockID == icon.id,
                        isDarkPreview: isDarkPreview,
                        localization: localization
                    ) {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            selectedIconID = icon.id
                        }
                    }
                }

                newIconCardTile
            }
        }
    }

    private var mainIconOverviewCard: some View {
        let appearance = MenuBarPreviewBackdrop.appearance(isDarkBackground: isDarkPreview) ?? .currentDrawing()
        let isDockTarget = store.appStatusGroups.dockID == nil
        let mainImageSmall = trioMainIconPreviewImage(appearance: appearance, scale: displayScale)
        let mainImageLarge = trioMainIconPreviewImage(appearance: appearance, scale: displayScale, pointSize: 120)

        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(localization.string(.menuBarGroupsMainIcon))
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(.primary)

                if isDockTarget {
                    Text(localization.string(.settingsTabDock))
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(Color.teal.opacity(0.16)))
                        .foregroundStyle(.teal)
                }

                Text("\(Int(store.iconSize.rounded())) pt")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.tertiary)

                Spacer(minLength: 4)

                if let rendered = mainImageSmall {
                    ZStack {
                        MenuBarPreviewBackdrop(isDarkBackground: isDarkPreview, cornerRadius: 6)
                        Image(nsImage: rendered)
                            .interpolation(.high)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                    }
                    .fixedSize()
                }

                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 6)

            Divider()
                .opacity(0.35)
                .padding(.horizontal, 12)

            if let large = mainImageLarge {
                Image(nsImage: large)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(maxHeight: 144)
                    .padding(8)
                    .background(MenuBarPreviewBackdrop(isDarkBackground: isDarkPreview, cornerRadius: SettingsMetrics.cardCorner))
                    .padding(12)
            }

            Text(localization.string(.settingsTabAppIcon) + " · " + localization.string(.settingsTabColors))
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
        }
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: SettingsMetrics.cardCorner, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: SettingsMetrics.cardCorner, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.16)) {
                selectedIconID = nil
                selectedTrioTarget = .main
            }
        }
        .accessibilityLabel(localization.string(.menuBarGroupsMainIcon))
    }

    private func ringInstanceOverviewCard(_ instance: MenuBarInstance) -> some View {
        let appearance = MenuBarPreviewBackdrop.appearance(isDarkBackground: isDarkPreview) ?? .currentDrawing()
        let name = MenuBarInstanceNaming.displayName(for: instance, localization: localization)
        let small = ringInstancePreviewImage(instance, appearance: appearance, scale: displayScale, pointSize: nil)
        let large = ringInstancePreviewImage(instance, appearance: appearance, scale: displayScale, pointSize: 120)
        let resolvedSize = instance.content.ring?.appearance?.iconSize ?? store.iconSize
        let sizePt = Int(resolvedSize.rounded())

        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(name)
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text("\(sizePt) pt")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.tertiary)

                Spacer(minLength: 4)

                if let rendered = small {
                    ZStack {
                        MenuBarPreviewBackdrop(isDarkBackground: isDarkPreview, cornerRadius: 6)
                        Image(nsImage: rendered)
                            .interpolation(.high)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                    }
                    .fixedSize()
                }

                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 6)

            Divider()
                .opacity(0.35)
                .padding(.horizontal, 12)

            if let large {
                Image(nsImage: large)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(maxHeight: 144)
                    .padding(8)
                    .background(MenuBarPreviewBackdrop(isDarkBackground: isDarkPreview, cornerRadius: SettingsMetrics.cardCorner))
                    .padding(12)
            }

            HStack {
                Text(instance.isEnabled ? localization.string(.appGroupsRunning) : localization.string(.appGroupsStopped))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Toggle("", isOn: Binding(
                    get: { instance.isEnabled },
                    set: { enabled in
                        var updated = instance
                        updated.isEnabled = enabled
                        store.updateMenuBarInstance(updated)
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 12)
        }
        .background(Color(nsColor: .controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: SettingsMetrics.cardCorner, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: SettingsMetrics.cardCorner, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.16)) {
                selectedIconID = nil
                selectedTrioTarget = .instance(instance.id)
            }
        }
        .accessibilityLabel(name)
    }

    private func ringInstancePreviewImage(
        _ instance: MenuBarInstance,
        appearance: NSAppearance,
        scale: CGFloat,
        pointSize: CGFloat?
    ) -> NSImage? {
        guard let fields = instance.content.ring else { return nil }
        let scene = IconInstanceSceneBuilder.scene(
            fields: fields,
            store: store,
            now: Date(),
            tracker: HardwareRingStatusTracker()
        )
        let targetSize = pointSize ?? CGFloat(fields.appearance?.iconSize ?? store.iconSize)
        return StatusIconRenderer.menuBarImage(
            scene: scene,
            size: targetSize,
            scale: scale,
            appearance: appearance
        )
    }

    private func createRingInstance() {
        guard store.menuBarInstances.instances.count < IconInstancesListModel.limit else { return }
        let nextIndex = ringInstances.count + 1
        let defaultName = localization.resolvedLanguage == .simplifiedChinese
            ? "系统圆环 #\(nextIndex)"
            : "Ring #\(nextIndex)"
        let instance = MenuBarInstance(
            name: defaultName,
            content: .ring(IconLayerFields(settings: store))
        )
        store.updateMenuBarInstance(instance)
        withAnimation(.easeInOut(duration: 0.16)) {
            selectedIconID = nil
            selectedTrioTarget = .instance(instance.id)
        }
    }

    private func trioMainIconPreviewImage(appearance: NSAppearance, scale: CGFloat, pointSize: CGFloat) -> NSImage? {
        let baseStatus: MenuBarStatus
        if let statusStore {
            let raw = MenuBarStatus(snapshot: statusStore.snapshot)
            let scalar = raw.volume.scalar ?? 0
            baseStatus = MenuBarStatus(
                battery: raw.battery,
                wifi: raw.wifi,
                connection: raw.connection,
                volume: MenuBarVolumeStatus(
                    scalar: scalar > 0 && !raw.volume.isMuted ? scalar : 0.75,
                    isMuted: false,
                    deviceName: raw.volume.deviceName
                )
            )
        } else {
            baseStatus = .placeholder
        }
        let scene = IconPreviewScene.make(
            status: baseStatus,
            configuration: IconPresentationConfiguration(
                battery: store.batteryIconOptions,
                connection: store.connectionIconOptions,
                volume: VolumeIconOptions(
                    displayStyle: store.effectiveBottomIndicatorStyle,
                    ringStrokeScale: store.ringStrokeStyle.scale
                ),
                bluetooth: store.bluetoothAudioIconOptions,
                iconShape: store.ringShape
            ),
            bottomIndicatorSource: store.bottomIndicatorSource
        )
        return StatusIconRenderer.menuBarImage(
            scene: scene,
            size: pointSize,
            scale: scale,
            appearance: appearance
        )
    }

    private var newIconCardTile: some View {
        let newRingLabel = localization.resolvedLanguage == .simplifiedChinese
            ? "新建系统状态圆环"
            : "New System Ring"
        return VStack(spacing: 12) {
            ZStack {
                Circle()
                    .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [5, 5]))
                    .foregroundStyle(Color.secondary.opacity(0.38))
                    .frame(width: 52, height: 52)
                Image(systemName: "plus")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }
            VStack(spacing: 8) {
                Button(localization.string(.appGroupsNew)) {
                    showCreateCardPicker = true
                }
                .disabled(runtime.apps.isEmpty)
                .popover(isPresented: $showCreateCardPicker, arrowEdge: .bottom) {
                    AppStatusSearchablePickerPopover(
                        targetIcon: nil,
                        listOnly: $listOnly,
                        store: store,
                        runtime: runtime,
                        placeholder: searchAppsPlaceholder,
                        localization: localization,
                        onSelect: { app, _ in
                            showCreateCardPicker = false
                            addOrMoveApp(app, to: nil, openCreatedDetail: true)
                        }
                    )
                }

                Button(newRingLabel) {
                    createRingInstance()
                }
                .disabled(store.menuBarInstances.instances.count >= IconInstancesListModel.limit)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 254)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.65))
        .clipShape(RoundedRectangle(cornerRadius: SettingsMetrics.cardCorner, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: SettingsMetrics.cardCorner, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 1.2, dash: [6, 5]))
                .foregroundStyle(Color.primary.opacity(0.16))
        )
    }

    // MARK: - Detail Configuration View (Drill-down on Click)

    @ViewBuilder
    private func detailContent(for icon: AppStatusIcon) -> some View {
        let output = runtime.presentations.first { $0.id == icon.id }
        let resolvedSize = icon.resolvedIconSize(defaultSize: store.iconSize)

        // Top Navigation Bar (`< 返回` | `#1 #2 ...` | `删除`)
        HStack(spacing: 10) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    selectedIconID = nil
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11, weight: .semibold))
                    Text(localization.string(.commonBack))
                        .font(.system(size: 12.5, weight: .medium))
                }
            }

            if store.appStatusGroups.icons.count > 1 {
                Picker("", selection: $selectedIconID) {
                    ForEach(store.appStatusGroups.icons) { candidate in
                        Text("#\(candidate.number)").tag(Optional(candidate.id))
                    }
                }
                .labelsHidden()
                .accessibilityLabel(localization.string(.appGroupsTitle))
                .frame(width: SettingsMetrics.compactMenuPickerWidth)
            } else {
                Text("#\(icon.number)")
                    .font(.system(size: 14, weight: .semibold, design: .monospaced))
            }

            Spacer()

            Button(role: .destructive) {
                confirm(.menuBarGroupsDelete, message: "#\(icon.number)") {
                    $0.remove(iconID: icon.id)
                }
            } label: {
                Label(localization.string(.menuBarGroupsDelete), systemImage: "trash")
            }
        }

        // Large Interactive Anatomy Preview Card for `#N`
        SettingsGroup("#\(icon.number) · \(localization.string(.menuBarEditorPreview))") {
            HStack(spacing: 20) {
                AppGroupMagnifiedPreview(
                    scene: output?.scene ?? fallbackScene(for: icon),
                    isDark: isDarkPreview
                )
                .frame(maxWidth: 176)

                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Text("#\(icon.number)")
                            .font(.system(size: 16, weight: .bold, design: .monospaced))
                        if store.appStatusGroups.dockID == icon.id {
                            Text(localization.string(.settingsTabDock))
                                .font(.system(size: 10.5, weight: .semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.teal.opacity(0.18)))
                                .foregroundStyle(.teal)
                        }
                        if output?.available == false {
                            Text(localization.string(.appGroupsWaiting))
                                .font(.system(size: 10.5, weight: .medium))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(Color.orange.opacity(0.18)))
                                .foregroundStyle(.orange)
                        }
                    }

                    Text("\(localization.string(.settingsIconSize)): \(Int(resolvedSize)) pt"
                         + (icon.iconSize == nil ? " (\(localization.string(.menuBarGroupsFollowMainIcon)))" : ""))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)

                    Text(bottomCaption(icon, output, localization))
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)

                    if let output {
                        ForEach(output.sections) { section in
                            let names = section.rows.map(\.name).joined(separator: ", ")
                            Text(slotName(section.id, localization) + " · " + names)
                                .font(.callout)
                                .fixedSize(horizontal: false, vertical: true)
                                .help(names)
                        }
                    }

                    if output?.hasActiveUnread == true {
                        Button(localization.string(.appGroupsClear)) {
                            runtime.clear(iconID: icon.id)
                        }
                        .controlSize(.small)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, SettingsMetrics.rowPaddingH)
            .padding(.vertical, 14)
        }

        // Appearance & Layout Group (Icon Size, Peripheral Points, Bottom Activity, Dock)
        SettingsGroup {
            SettingsRow(
                "menubar.rectangle",
                tint: .indigo,
                title: localization.string(.settingsIconSize),
                subtitle: localization.string(.settingsIconSizeDescription)
            ) {
                VStack(alignment: .trailing, spacing: 4) {
                    Picker("", selection: Binding(
                        get: { icon.iconSize != nil },
                        set: { isCustom in
                            update(icon.id) {
                                $0.iconSize = isCustom ? store.iconSize.rounded() : nil
                            }
                        }
                    )) {
                        Text(localization.string(.menuBarGroupsFollowMainIcon)).tag(false)
                        Text(localization.string(.collectionPresetCustom)).tag(true)
                    }
                    .labelsHidden()
                    .frame(width: SettingsMetrics.menuPickerWidth)

                    HStack(spacing: 8) {
                        Slider(
                            value: Binding(
                                get: { Double(resolvedSize) },
                                set: { newValue in
                                    let rounded = min(
                                        AppStatusIcon.iconSizeRange.upperBound,
                                        max(AppStatusIcon.iconSizeRange.lowerBound, newValue.rounded())
                                    )
                                    update(icon.id) { $0.iconSize = rounded }
                                }
                            ),
                            in: AppStatusIcon.iconSizeRange, step: 1
                        )
                        .disabled(icon.iconSize == nil)
                        .frame(width: 104)
                        .controlSize(.small)
                        .accessibilityLabel(localization.string(.settingsIconSize))
                        .accessibilityValue(
                            localization.format(.settingsIconSizeAccessibilityValue, Int(resolvedSize))
                        )

                        Text("\(Int(resolvedSize)) pt")
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(width: 48, alignment: .trailing)
                    }
                }
            }
            .settingsRowAnchor("appGroups.size")
            .id("appGroups.size")

            SettingsDivider()

            SettingsRow(
                "circle.dotted",
                tint: .blue,
                title: localization.string(.appGroupsPoints),
                subtitle: output?.available == false ? localization.string(.appGroupsWaiting) : nil
            ) {
                Picker("", selection: Binding(
                    get: { icon.pointCount },
                    set: { count in update(icon.id) { $0.resize(to: count) } }
                )) {
                    ForEach(0...6, id: \.self) { Text("\($0)").tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 212)
            }
            .settingsRowAnchor("appGroups.points")
            .id("appGroups.points")

            SettingsDivider()

            SettingsRow(
                "circle.bottomhalf.filled",
                tint: .indigo,
                title: localization.string(.appGroupsBottom),
                subtitle: bottomCaption(icon, output, localization)
            ) {
                Picker(localization.string(.appGroupsBottom), selection: Binding(
                    get: { icon.bottomSource },
                    set: { source in update(icon.id) { $0.bottomSource = source } }
                )) {
                    ForEach(AppStatusBottomSource.allCases, id: \.self) { source in
                        Text(localization.string(source.pickerTitle)).tag(source)
                            .disabled(source == .activity && !SystemProtectionActivityReader.supportsSnapshot)
                    }
                }
                .labelsHidden()
                .frame(width: SettingsMetrics.menuPickerWidth)
            }
            .settingsRowAnchor("appGroups.activity")
            .id("appGroups.activity")

            if icon.bottomSource == .unreadLength {
                SettingsDivider()
                SettingsRow(title: localization.string(.appGroupsDegrees)) {
                    let degrees = "\(icon.unreadDegreesPerItem.formatted())°"
                    Slider(value: Binding(
                        get: { icon.unreadDegreesPerItem },
                        set: { value in update(icon.id) { $0.unreadDegreesPerItem = value } }
                    ), in: AppStatusIcon.unreadDegreesRange, step: 1)
                    .frame(width: SettingsMetrics.menuPickerWidth)
                    .accessibilityLabel(localization.string(.appGroupsDegrees))
                    .accessibilityValue(degrees)
                    Text(degrees).monospacedDigit().frame(width: 48, alignment: .trailing)
                }
            }
            if let hint = icon.bottomSource.hint {
                SettingsHintRow(text: localization.string(hint))
            }

            SettingsDivider()
            SettingsToggleRow(
                symbol: "app.badge",
                tint: .red,
                title: localization.string(.appGroupsBadge),
                isOn: Binding(
                    get: { icon.showsUnreadBadge },
                    set: { visible in update(icon.id) { $0.showsUnreadBadge = visible } }
                )
            )

            if icon.showsUnreadBadge || icon.bottomSource == .unreadDots || icon.bottomSource == .unreadLength,
               let guidance = output?.unreadGuidance(localization) {
                SettingsHintRow(text: guidance)
            }

            SettingsDivider()

            SettingsToggleRow(
                symbol: "dock.rectangle",
                tint: .teal,
                title: localization.string(.settingsTabDock),
                isOn: Binding(
                    get: { store.appStatusGroups.dockID == icon.id },
                    set: { on in edit { $0.dockID = on ? icon.id : nil } }
                )
            )
        }

        scaleSettings(icon, output: output)

        panelCustomizationSettings(icon)

        // Members Group (With Real App Icons & Searchable App Picker)
        SettingsGroup(localization.string(.menuBarGroupsMembers)) {
            if icon.members.contains(where: { $0.position != nil }) {
                SettingsHintRow(text: localization.string(.appGroupsDockBadgeHint))
            }
            if output?.needsBadgePermission == true {
                SettingsRow(title: localization.string(.appGroupsAccessibility)) {
                    Button(localization.string(.appGroupsRequestAccess)) {
                        AccessibilityPermission.requestAccessibilityGrant()
                    }
                    Button(localization.string(.personalPermissionOpen)) {
                        AccessibilityPermission.openSettings()
                    }
                }
            }
            ForEach(Array(icon.members.enumerated()), id: \.element.id) { idx, member in
                if idx > 0 {
                    SettingsDivider()
                }
                memberRow(member, icon: icon, output: output)
            }
            SettingsDivider()
            SettingsRow(title: localization.string(.menuBarEditorAdd)) {
                searchableAddButton(targetIcon: icon, isPresented: $showMemberPicker)
            }
        }
        .settingsRowAnchor("appGroups.members")
        .id("appGroups.members")
    }

    private func panelCustomizationSettings(_ icon: AppStatusIcon) -> some View {
        let previewTitle = localization.resolvedLanguage == .simplifiedChinese
            ? "在状态面板中显示放大预览"
            : localization.string(.menuBarEditorPreview)
        let availableSections = PopupSection.allCases.filter { $0 != .hardwareMonitor }
        return SettingsGroup(localization.string(.settingsTabPanel)) {
            SettingsToggleRow(
                symbol: "magnifyingglass.circle",
                tint: .purple,
                title: previewTitle,
                isOn: Binding(
                    get: { icon.showsMagnifiedPreview },
                    set: { on in update(icon.id) { $0.showsMagnifiedPreview = on } }
                )
            )
            ForEach(availableSections) { section in
                SettingsDivider()
                SettingsToggleRow(
                    symbol: section.systemImage,
                    tint: .secondary,
                    title: localization.string(section.titleKey),
                    isOn: Binding(
                        get: { icon.panelSections.contains(section.rawValue) },
                        set: { enabled in
                            update(icon.id) { target in
                                if enabled {
                                    if !target.panelSections.contains(section.rawValue) {
                                        target.panelSections.append(section.rawValue)
                                    }
                                } else {
                                    target.panelSections.removeAll { $0 == section.rawValue }
                                }
                            }
                        }
                    )
                )
            }
        }
    }

    private func scaleRow(
        title: String, subtitle: String?, value: Double, range: ClosedRange<Double>,
        step: Double, onChange: @escaping @MainActor @Sendable (Double) -> Void
    ) -> some View {
        let percent = "\(Int((value * 100).rounded()))%"
        return SettingsRow(title: title, subtitle: subtitle) {
            Slider(value: Binding(
                get: { min(range.upperBound, max(range.lowerBound, value)) },
                set: { value in onChange(value) }
            ), in: range, step: step)
            .frame(width: SettingsMetrics.menuPickerWidth)
            .accessibilityLabel(title)
            .accessibilityValue(percent)
            Text(percent)
                .monospacedDigit()
                .frame(width: 48, alignment: .trailing)
        }
    }

    private func scaleSettings(_ icon: AppStatusIcon, output: AppStatusPresentation?) -> some View {
        SettingsGroup(localization.string(.appGroupsScale)) {
            ForEach(0...icon.pointCount, id: \.self) { slot in
                if slot > 0 { SettingsDivider() }
                let title = slotName(slot, localization)
                let names = output?.rows.filter { $0.member.position == slot }.map(\.name) ?? []
                scaleRow(
                    title: title, subtitle: names.isEmpty ? nil : names.joined(separator: ", "),
                    value: icon.scale(at: slot),
                    range: slot == 0 ? IconCenterSizingPolicy.percentageRange : AppStatusIcon.slotScaleRange,
                    step: slot == 0 ? IconCenterSizingPolicy.percentageStep : 0.05
                ) { value in
                    update(icon.id) {
                        if slot == 0 { $0.setCenterSizePercentage(value) }
                        else { $0.setScale(value, at: slot) }
                    }
                }
            }
            if icon.bottomSource != .none {
                SettingsDivider()
                scaleRow(
                    title: localization.string(.iconDesignerSlotFooter) + " · " + localization.string(.iconDesignerControlStrokeScale),
                    subtitle: nil, value: icon.footerStrokePercentage ?? 1,
                    range: IconStrokeSizingPolicy.interactiveScaleRange,
                    step: IconStrokeSizingPolicy.percentageStep
                ) { value in
                    update(icon.id) { $0.setFooterStrokePercentage(value) }
                }
            }
            SettingsDivider()
            SettingsRow(title: localization.string(.appGroupsScale)) {
                Button(localization.string(.settingsHardwareRingReset)) {
                    update(icon.id) { $0.resetScales() }
                }
                .disabled(icon.slotScales.isEmpty && icon.centerSizePercentage == 1 && icon.footerStrokePercentage == 1)
            }
        }
        .settingsRowAnchor("appGroups.scale")
        .id("appGroups.scale")
    }

    // MARK: - Member Row (With Real App Icon & Group Signal Inheritance)

    private func memberRow(
        _ member: AppStatusMember,
        icon: AppStatusIcon,
        output: AppStatusPresentation?
    ) -> some View {
        let row = output?.rows.first { $0.id == member.id }
        let discovered = row?.app ?? runtime.apps.first { $0.matches(member) }
        let name = row?.name ?? discovered?.name ?? member.id
        let label = row?.description(localization) ?? localization.string(member.position == nil ? .appGroupsListHint : .appGroupsWaiting)

        return VStack(spacing: 0) {
            SettingsRow(
                title: name,
                subtitle: label,
                leading: {
                    if let row, row.app != nil {
                        AppStatusMemberGlyph(row: row, artwork: runtime.artwork[member.id], size: SettingsMetrics.iconSize)
                    } else {
                        Image(systemName: "questionmark.app.dashed").foregroundStyle(.secondary)
                            .frame(width: SettingsMetrics.iconSize, height: SettingsMetrics.iconSize)
                    }
                },
                trailing: {
                    Picker("", selection: Binding(
                        get: { member.position ?? -1 },
                        set: { rawSlot in
                            let newSlot: Int? = rawSlot < 0 ? nil : rawSlot
                            var moved = member
                            moved.position = newSlot
                            edit {
                                $0.bind(moved, to: icon.id, confirmed: true, supported: discovered?.signals ?? [])
                            }
                        }
                    )) {
                        Text(localization.string(.appGroupsList)).tag(-1)
                        Text(localization.string(.menuBarEditorCenter)).tag(0)
                        ForEach(0..<icon.pointCount, id: \.self) {
                            Text("● \($0 + 1)").tag($0 + 1)
                        }
                    }
                    .labelsHidden()
                    .frame(width: SettingsMetrics.compactMenuPickerWidth)

                    if discovered != nil {
                        Button {
                            expanded = expanded == member.id ? nil : member.id
                        } label: {
                            Image(systemName: "slider.horizontal.3")
                        }
                        .help(localization.string(.appGroupsCapabilities))
                        .accessibilityLabel(localization.string(.appGroupsCapabilities))
                    }

                    Button {
                        let note = icon.members.count == 1 ? "\n" + localization.string(.appGroupsLast) : ""
                        confirm(.menuBarGroupsRemove, message: name + note) {
                            $0.remove(app: member.id, confirmed: true)
                        }
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .help(localization.string(.menuBarGroupsRemove))
                }
            )

            if member.position != nil, discovered != nil {
                SettingsToggleRow(
                    symbol: "app.badge",
                    title: localization.string(.appGroupsUseDockBadge),
                    isOn: Binding(
                        get: { member.signals.contains(.messages) },
                        set: { enabled in
                            modify(member.id, in: icon.id) {
                                if enabled { $0.signals.insert(.messages) }
                                else {
                                    $0.signals.remove(.messages)
                                    if $0.signals.isEmpty { $0.signals.insert(.running) }
                                }
                            }
                        }
                    )
                )
            }

            if expanded == member.id, let app = discovered {
                let capabilities = Dictionary(grouping: AppSignal.allCases.filter { app.signals.contains($0) }) {
                    app.capability($0, restricted: row?.connectionRestricted == true)
                }
                ForEach(AppCapability.allCases, id: \.self) { grade in
                    let signals = capabilities[grade] ?? []
                    if !signals.isEmpty {
                        SettingsHintRow(text: localization.string(grade.title) + " · " +
                            signals.map { localization.string($0.title) }.joined(separator: ", "))
                    }
                }
                if member.position != nil, app.signals.contains(.connection) {
                    SettingsToggleRow(
                        symbol: "network",
                        title: "Clash Verge · " + localization.string(.iconPreviewNetworkConnectionState),
                        isOn: Binding(
                            get: { member.signals.contains(.connection) },
                            set: { enabled in
                                modify(member.id, in: icon.id) {
                                    $0.signals.insert(.running)
                                    if enabled { $0.signals.insert(.connection) }
                                    else { $0.signals.remove(.connection) }
                                }
                            }
                        )
                    )
                }
                if member.position != nil {
                    ForEach(app.configurableConditions, id: \.self) { state in
                        SettingsRow(title: state.title(localization)) {
                            ColorPicker("", selection: colorBinding(member, icon.id, state), supportsOpacity: false)
                                .labelsHidden()
                                .accessibilityLabel(state.title(localization))
                        }
                    }
                    SettingsRow(title: localization.string(.settingsBatteryColorsReset)) {
                        Button(localization.string(.settingsHardwareRingReset)) {
                            modify(member.id, in: icon.id) { $0.colors = [:] }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Searchable App Picker Button & Actions

    private func searchableAddButton(targetIcon: AppStatusIcon?, isPresented: Binding<Bool>) -> some View {
        Button {
            isPresented.wrappedValue = true
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .semibold))
                Text(localization.string(.menuBarEditorAdd))
            }
        }
        .disabled(runtime.apps.isEmpty)
        .popover(isPresented: isPresented, arrowEdge: .bottom) {
            AppStatusSearchablePickerPopover(
                targetIcon: targetIcon,
                listOnly: $listOnly,
                store: store,
                runtime: runtime,
                placeholder: searchAppsPlaceholder,
                localization: localization,
                onSelect: { app, requestedSlot in
                    isPresented.wrappedValue = false
                    addOrMoveApp(app, to: targetIcon, requestedSlot: requestedSlot, openCreatedDetail: targetIcon != nil)
                }
            )
        }
    }

    private func addOrMoveApp(_ app: DiscoveredApp, to targetIcon: AppStatusIcon?, requestedSlot: Int? = nil, openCreatedDetail: Bool) {
        let owner = store.appStatusGroups.owner(of: app.id)
        let slot: Int?
        if let targetIcon {
            if let requestedSlot {
                slot = requestedSlot < 0 ? nil : requestedSlot
            } else {
                slot = (0...targetIcon.pointCount).first { position in
                    !targetIcon.members.contains { $0.position == position }
                }
            }
        } else {
            slot = listOnly ? nil : 0
        }
        let candidate = AppStatusMember(id: app.id, team: app.team, position: slot)
        if let owner {
            let note = owner.members.count == 1 ? "\n" + localization.string(.appGroupsLast) : ""
            confirm(.appGroupsMove, message: "\(app.name) · #\(owner.number)" + note) {
                $0.bind(candidate, to: targetIcon?.id, confirmed: true, supported: app.signals)
            }
        } else {
            var createdID: UUID?
            let beforeIDs = Set(store.appStatusGroups.icons.map(\.id))
            edit {
                $0.bind(candidate, to: targetIcon?.id, supported: app.signals)
                if targetIcon == nil {
                    createdID = $0.icons.first { !beforeIDs.contains($0.id) }?.id
                }
            }
            if openCreatedDetail, let createdID {
                selectedIconID = createdID
            }
        }
    }

    private func colorBinding(_ member: AppStatusMember, _ icon: UUID, _ state: AppCondition) -> Binding<Color> {
        Binding(
            get: {
                let value = member.color(for: state)
                return swiftUIColor(value)
            },
            set: { color in
                guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return }
                modify(member.id, in: icon) {
                    $0.colors[state.rawValue] = IconRGBA(
                        red: rgb.redComponent,
                        green: rgb.greenComponent,
                        blue: rgb.blueComponent,
                        alpha: 1
                    ).normalized()
                }
            }
        )
    }

    private func confirm(_ key: LocalizationKey, message: String, change: (inout AppStatusConfiguration) -> Void) {
        var next = store.appStatusGroups
        change(&next)
        pending = Pending(
            action: localization.string(key),
            message: message,
            original: store.appStatusGroups,
            next: next
        )
    }

    private func edit(_ change: (inout AppStatusConfiguration) -> Void) {
        var next = store.appStatusGroups
        change(&next)
        store.setAppStatusGroups(next)
    }

    private func update(_ id: UUID, change: (inout AppStatusIcon) -> Void) {
        edit { config in
            if let index = config.icons.firstIndex(where: { $0.id == id }) {
                change(&config.icons[index])
            }
        }
    }

    private func modify(_ member: String, in icon: UUID, change: (inout AppStatusMember) -> Void) {
        update(icon) { value in
            if let index = value.members.firstIndex(where: { $0.id == member }) {
                change(&value.members[index])
            }
        }
    }
}

// MARK: - Searchable App Picker Popover (With Real App Icons, Search, and Live Preview)

@MainActor
private struct AppStatusSearchablePickerPopover: View {
    let targetIcon: AppStatusIcon?
    @Binding var listOnly: Bool
    @ObservedObject var store: SettingsStore
    @ObservedObject var runtime: AppStatusRuntime
    private var apps: [DiscoveredApp] { runtime.apps }
    let placeholder: String
    @ObservedObject var localization: Localization
    let onSelect: (DiscoveredApp, Int?) -> Void
    @State private var requestedSlot: Int?

    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var scheme
    @State private var query = ""
    @State private var hoveredID: String?

    private var eligibleApps: [DiscoveredApp] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return apps.filter { app in
            if let targetIcon, store.appStatusGroups.owner(of: app.id)?.id == targetIcon.id {
                return false
            }
            guard !trimmed.isEmpty else { return true }
            let bundleFile = app.url.deletingPathExtension().lastPathComponent
            return app.name.localizedCaseInsensitiveContains(trimmed)
                || bundleFile.localizedCaseInsensitiveContains(trimmed)
                || app.id.localizedCaseInsensitiveContains(trimmed)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                if targetIcon == nil {
                    // Live preview of the new icon mode (Center + 4 points vs Fold-only 0 points)
                    HStack(spacing: 10) {
                        if let preview = newIconPreviewImage {
                            Image(nsImage: preview)
                                .interpolation(.high)
                        }
                        Picker("", selection: $listOnly) {
                            Text(localization.string(.menuBarEditorCenter)).tag(false)
                            Text(localization.string(.appGroupsList)).tag(true)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                    }
                } else if let targetIcon {
                    Picker(localization.string(.appGroupsTitle), selection: $requestedSlot) {
                        Text(localization.string(.appGroupsAutomatic)).tag(Int?.none)
                        Text(localization.string(.appGroupsList)).tag(Optional(-1))
                        ForEach(0...targetIcon.pointCount, id: \.self) { slot in
                            let names = targetIcon.members.filter { $0.position == slot }.map { member in
                                apps.first { $0.matches(member) }?.name ?? member.id
                            }
                            Text(([slotName(slot, localization)] + names).joined(separator: " · "))
                                .tag(Optional(slot))
                        }
                    }
                }

                SettingsSearchField(text: $query, placeholder: placeholder)
                    .frame(height: 24)
            }
            .padding(12)

            Divider()

            if eligibleApps.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 18))
                        .foregroundStyle(.tertiary)
                    Text(localization.string(.settingsSearchNoResults))
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(20)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(eligibleApps) { app in
                            let owner = store.appStatusGroups.owner(of: app.id)
                            let isHovered = hoveredID == app.id
                            Button {
                                onSelect(app, requestedSlot)
                            } label: {
                                HStack(spacing: 10) {
                                    AppStatusPickerGlyph(app: app, runtime: runtime)

                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(app.name)
                                            .font(.system(size: 12.5, weight: .medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        Text(localization.string(.appGroupsAvailable) + " · " +
                                            AppSignal.allCases.filter { app.signals.contains($0) }
                                                .map { localization.string($0.title) }.joined(separator: ", "))
                                            .font(.caption).foregroundStyle(.secondary)
                                        Text(app.id)
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(.tertiary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }

                                    Spacer(minLength: 6)

                                    if let owner {
                                        Text("#\(owner.number)")
                                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Capsule().fill(Color.primary.opacity(0.08)))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(isHovered ? Color.accentColor.opacity(0.14) : Color.clear)
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .onHover { inside in
                                if inside {
                                    hoveredID = app.id
                                } else if hoveredID == app.id {
                                    hoveredID = nil
                                }
                            }
                        }
                    }
                    .padding(8)
                }
            }
        }
        .frame(width: 336, height: 392)
    }

    private var newIconPreviewImage: NSImage? {
        let appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua) ?? .currentDrawing()
        let sampleScene = IconSceneState(
            aggregate: AggregateIconSceneState(
                pointCount: listOnly ? 0 : 4,
                points: listOnly ? [] : [
                    .filled(color: AggregateBuiltInPalette.activeGreen),
                    .unknownHollow,
                    .unknownHollow,
                    .unknownHollow,
                ],
                center: listOnly
                    ? .foldOnlyContainerGlyph
                    : .statusDisc(color: AggregateBuiltInPalette.idleBlue, symbolName: nil),
                bottomActivity: .hidden,
                badge: .none
            )
        )
        return StatusIconRenderer.aggregateMenuBarImage(
            scene: sampleScene,
            height: CGFloat(store.iconSize),
            scale: displayScale,
            appearance: appearance
        )
    }
}

// MARK: - Overview card and shared preview

@MainActor
private struct AppGroupOverviewCard: View {
    let icon: AppStatusIcon
    let output: AppStatusPresentation?
    let defaultIconSize: Double
    let isDockTarget: Bool
    let isDarkPreview: Bool
    @ObservedObject var localization: Localization
    let onOpen: () -> Void

    @Environment(\.displayScale) private var displayScale
    @State private var isHovered = false

    var body: some View {
        let resolvedSize = icon.resolvedIconSize(defaultSize: defaultIconSize)
        let appearance = MenuBarPreviewBackdrop.appearance(isDarkBackground: isDarkPreview) ?? .currentDrawing()
        let scene = output?.scene ?? IconPresentationMapper.aggregate(
            icon: icon,
            rows: [],
            badge: .none,
            activity: .unavailable(reason: .unsupportedOrMissingState)
        )

        Button(action: onOpen) {
            VStack(spacing: 0) {
                // Card Header: `#1`, Dock badge, Custom size tag, and 1:1 Menu-Bar Raster Pill
                HStack(spacing: 6) {
                    Text("#\(icon.number)")
                        .font(.system(size: 13.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(.primary)

                    if isDockTarget {
                        Text(localization.string(.settingsTabDock))
                            .font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(Color.teal.opacity(0.16)))
                            .foregroundStyle(.teal)
                    }

                    Text("\(Int(resolvedSize)) pt")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.tertiary)

                    Spacer(minLength: 4)

                    // Real 1:1 rendered menu-bar icon inside mini backdrop pill
                    if let rendered = StatusIconRenderer.aggregateMenuBarImage(
                        scene: scene,
                        height: resolvedSize,
                        scale: displayScale,
                        appearance: appearance
                    ) {
                        ZStack {
                            MenuBarPreviewBackdrop(isDarkBackground: isDarkPreview, cornerRadius: 6)
                            Image(nsImage: rendered)
                                .interpolation(.high)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                        }
                        .fixedSize()
                    }

                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 6)

                Divider()
                    .opacity(0.35)
                    .padding(.horizontal, 12)

                AppGroupMagnifiedPreview(scene: scene, isDark: isDarkPreview)
                    .padding(12)
                Text(bottomCaption(icon, output, localization))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
            }
            .background(Color(nsColor: .controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: SettingsMetrics.cardCorner, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: SettingsMetrics.cardCorner, style: .continuous)
                    .strokeBorder(
                        isHovered ? Color.accentColor.opacity(0.65) : Color.primary.opacity(0.08),
                        lineWidth: isHovered ? 1.5 : 1
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel(output?.summary(localization) ?? "#\(icon.number)")
    }
}

private extension AppStatusBottomSource {
    var hint: LocalizationKey? {
        switch self {
        case .activity: .appGroupsActivityHint
        case .unreadDots: .appGroupsDotsHint
        case .unreadLength: .appGroupsLengthHint
        default: nil
        }
    }

    var pickerTitle: LocalizationKey {
        switch self {
        case .none: .appGroupsEmpty
        case .activity: .appGroupsActivity
        case .unreadDots: .appGroupsUnreadDots
        case .unreadLength: .appGroupsUnreadLength
        case .battery: .settingsBottomIndicatorSourceBattery
        case .volume: .settingsBottomIndicatorSourceVolume
        }
    }
}

@MainActor
private func bottomCaption(_ icon: AppStatusIcon, _ output: AppStatusPresentation?, _ text: Localization) -> String {
    let source = text.string(icon.bottomSource.pickerTitle)
    guard icon.bottomSource != .none else { return text.string(.appGroupsBottom) + " · " + source }
    if let output, output.icon.bottomSource == icon.bottomSource, let summary = output.bottomSummary(text) {
        return summary
    }
    return source + " · " + text.string(.hardwareDetailUnavailable)
}

@MainActor
private func slotName(_ slot: Int?, _ text: Localization) -> String {
    guard let slot else { return text.string(.appGroupsList) }
    return slot == 0 ? text.string(.menuBarEditorCenter) : "● \(slot)"
}

@MainActor
private struct AppGroupMagnifiedPreview: View {
    let scene: IconSceneState
    let isDark: Bool
    @Environment(\.displayScale) private var scale

    var body: some View {
        let appearance = MenuBarPreviewBackdrop.appearance(isDarkBackground: isDark) ?? .currentDrawing()
        if let image = StatusIconRenderer.aggregateMenuBarImage(
            scene: scene, height: 144, scale: scale, appearance: appearance
        ) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(maxHeight: 144)
                .padding(8)
                .background(MenuBarPreviewBackdrop(isDarkBackground: isDark, cornerRadius: SettingsMetrics.cardCorner))
                .accessibilityHidden(true)
        }
    }
}

private func swiftUIColor(_ rgba: IconRGBA) -> Color {
    Color(red: rgba.red, green: rgba.green, blue: rgba.blue, opacity: rgba.alpha)
}
