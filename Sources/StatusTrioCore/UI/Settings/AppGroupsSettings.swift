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
    @State private var editingSlot: Int?
    @State private var editingApp: String?
    @State private var listOnly = false
    @Environment(\.openSettingsSection) private var openSettingsSection
    @State private var editingPanel = false
    @State private var selectedModule: String?
    @State private var selectedSlot = 0
    @State private var showHidden = false
    @State private var renaming: UUID?
    @State private var draftName = ""
    @State private var showCreateCardPicker = false
    @State private var showMemberPicker = false
    @State private var showBadgePicker = false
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
        store.menuBarInstances.instances.filter { $0.content.isRing }
    }

    enum MenuBarPreviewEntry: Identifiable {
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
    }

    private var orderedPreviewEntries: [MenuBarPreviewEntry] {
        let all = Self.previewEntries(config: store.appStatusGroups, rings: ringInstances,
                                      showsMain: store.appIconVisibility.showsMainIcon, dock: store.showsDockIcon)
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

    static func previewEntries(config: AppStatusConfiguration, rings: [MenuBarInstance],
                               showsMain: Bool, dock: Bool) -> [MenuBarPreviewEntry] {
        var entries = rings.filter(\.isEnabled).map(MenuBarPreviewEntry.ring)
        for icon in config.icons where config.isDisplayed(icon, dock: dock) {
            entries.append(.appGroup(icon))
        }
        if showsMain || (dock && config.dockID == nil) { entries.append(.main) }
        return entries
    }

    private func commitPreviewOrder(_ keys: [String]) {
        menuBarPreviewOrder = keys
        StatusItemPlacement.savePreviewOrder(keys, defaults: store.defaults)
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
                    showPanel: $editingPanel,
                    onBack: {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            selectedTrioTarget = nil
                        }
                    }
                )
            } else if let icon = selectedIcon, let slot = editingSlot, slot <= icon.pointCount {
                SettingsPage { slotPage(icon, slot: slot) }
            } else if let icon = selectedIcon {
                SettingsPage {
                    pinnedMenuBarPreview
                    detailContent(for: icon)
                }
                .id(icon.id)
            } else {
                SettingsPage(pinnedHeader: {
                    pinnedMenuBarPreview
                }) {
                    overviewContent
                }
            }
        }
        .environment(\.settingsSearchReveal, pageReveal)
        .onAppear {
            menuBarPreviewOrder = StatusItemPlacement.loadPreviewOrder(defaults: store.defaults)
            revealSetting()
        }
        .onChange(of: selectedIconID) { _ in selectedSlot = 0; closeSlot() }
        .onChange(of: selectedIcon?.pointCount) { count in
            if selectedSlot > (count ?? 0) { selectedSlot = 0; closeSlot() }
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
        .alert(word("重命名", "Rename"), isPresented: Binding(
            get: { renaming != nil }, set: { if !$0 { renaming = nil } }
        ), presenting: renaming) { id in
            TextField(word("图标名称", "Icon name"), text: $draftName)
            Button(word("保存", "Save")) {
                update(id) { $0.name = String(draftName.prefix(64)) }
            }
            Button(localization.string(.settingsTransferCancel), role: .cancel) {}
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
        closeSlot()
        selectedTrioTarget = nil
        editingPanel = false
        if target.hasPrefix("appGroups.icon.") {
            let parts = target.dropFirst("appGroups.icon.".count).split(separator: ".", maxSplits: 1)
            guard let first = parts.first, let id = UUID(uuidString: String(first)) else { return }
            selectedTrioTarget = nil
            selectedIconID = id
            selectedModule = parts.dropFirst().first.map(String.init)
            editingPanel = selectedModule != nil
            return
        }
        let anchor = Self.revealAnchor(target, hasIcons: !store.appStatusGroups.icons.isEmpty)
        if ["appGroups.new", "appGroups.clear", "appGroups.dock"].contains(anchor) {
            selectedTrioTarget = nil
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
                        ? "总体预览 · 点击图标直接编辑，拖动或点 ‹ › 调整首页顺序"
                        : "Unified preview · Click any icon to edit, drag or use ‹ › to reorder cards"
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
                return "\(localization.string(.collectionGroupSystem)) · \(Int(store.iconSize.rounded()))pt"
            case .ring(let instance):
                let name = MenuBarInstanceNaming.displayName(for: instance, localization: localization)
                let pt = Int((instance.content.ring?.appearance?.iconSize ?? store.iconSize).rounded())
                return "\(name) · \(pt)pt"
            case .appGroup(let icon):
                let pt = Int(icon.resolvedIconSize(defaultSize: store.iconSize).rounded())
                return "\(icon.displayName) · \(pt)pt"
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

    private func word(_ chinese: String, _ english: String) -> String {
        aggregationText(localization, chinese, english)
    }

    private var overviewContent: some View {
        let config = store.appStatusGroups
        let dock = store.showsDockIcon
        let hidden = config.icons.filter { !config.isDisplayed($0, dock: dock) }
        let systemVisible = store.appIconVisibility.showsMainIcon || (dock && config.dockID == nil)
        let columns = [GridItem(.adaptive(minimum: 300), spacing: 16)]
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(word("正在显示", "Visible")).font(.headline)
                Spacer()
                Menu {
                    Button(word("空白图标", "Blank icon")) { create() }
                    Button(localization.string(.collectionGroupSystem)) { createRingInstance() }
                    Button(localization.string(.appGroupsTitle)) { showCreateCardPicker = true }
                        .disabled(runtime.apps.isEmpty)
                    Button(word("电池状态", "Battery")) { create(.battery, [.battery]) }
                    Button(word("实时网速", "Network speed")) {
                        var instance = MenuBarPreset.network.makeInstance()
                        instance.name = localization.string(.menuBarPresetNetwork)
                        instance.isEnabled = true
                        store.updateMenuBarInstance(instance)
                        openSettingsSection(.menuBarInstances)
                    }
                    .disabled(store.menuBarInstances.instances.count >= IconInstancesListModel.limit)
                    Button(word("网络", "Network")) { create(.none, [.network]) }
                    Button(word("硬件监控", "Hardware monitor")) { create(.none, [.hardwareMonitor]) }
                } label: {
                    Label(localization.string(.appGroupsNew), systemImage: "plus")
                }
                .fixedSize()
                .popover(isPresented: $showCreateCardPicker) {
                    AppStatusSearchablePickerPopover(
                        targetIcon: nil, listOnly: $listOnly, store: store, runtime: runtime,
                        placeholder: searchAppsPlaceholder, localization: localization
                    ) { app, _ in
                        showCreateCardPicker = false
                        addOrMoveApp(app, to: nil, openCreatedDetail: true)
                    }
                }
                .settingsRowAnchor("appGroups.new")
            }
            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(orderedPreviewEntries) { entry in
                    switch entry {
                    case .main: systemCard
                    case .ring(let instance): ringInstanceOverviewCard(instance)
                    case .appGroup(let icon): groupCard(icon)
                    }
                }
            }
            ForEach(store.menuBarInstances.instances.filter { !$0.content.isRing && $0.isEnabled }) { instance in
                textRow(instance)
            }
            if !hidden.isEmpty || !systemVisible || store.menuBarInstances.instances.contains(where: { !$0.isEnabled }) {
                DisclosureGroup(word("已隐藏", "Hidden"), isExpanded: $showHidden) {
                    LazyVGrid(columns: columns, spacing: 16) {
                        if !systemVisible { systemCard }
                        ForEach(ringInstances.filter { !$0.isEnabled }) { ringInstanceOverviewCard($0) }
                        ForEach(hidden) { groupCard($0) }
                        ForEach(store.menuBarInstances.instances.filter { !$0.content.isRing && !$0.isEnabled }) { instance in
                            textRow(instance)
                        }
                    }
                }
            }
        }
    }

    private func textRow(_ instance: MenuBarInstance) -> some View {
        SettingsRow("textformat", title: MenuBarInstanceNaming.displayName(for: instance, localization: localization)) {
            Button(word("编辑文字", "Edit text")) { openSettingsSection(.menuBarInstances) }
            Toggle("", isOn: Binding(get: { instance.isEnabled }, set: { enabled in
                var next = instance
                next.isEnabled = enabled
                store.updateMenuBarInstance(next)
            })).labelsHidden().accessibilityLabel(localization.string(.menuBarEditorShowInMenuBar))
        }
    }

    private func create(_ bottom: AppStatusBottomSource = .none, _ sections: [PopupSection] = []) {
        var next = store.appStatusGroups
        guard let id = next.createIcon(bottom: bottom, sections: sections), store.setAppStatusGroups(next) else { return }
        editingPanel = false
        selectedIconID = id
    }

    private var systemCard: some View {
        mainIconOverviewCard
            .overlay(alignment: .topTrailing) {
                Menu {
                    Button(localization.string(.settingsTabPanel)) {
                        selectedIconID = nil
                        editingPanel = true
                        selectedTrioTarget = .main
                    }
                    placement(nil)
                } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).fixedSize().padding(12)
            }
    }

    private func groupCard(_ icon: AppStatusIcon) -> some View {
        AppGroupOverviewCard(
            icon: icon, output: runtime.presentations.first { $0.id == icon.id },
            defaultIconSize: store.iconSize, isDockTarget: store.showsDockIcon && store.appStatusGroups.dockID == icon.id,
            isDarkPreview: isDarkPreview, localization: localization
        ) { selectedIconID = icon.id }
        .contextMenu { actions(icon) }
        .overlay(alignment: .topTrailing) { more(icon).padding(12) }
    }

    private func more(_ icon: AppStatusIcon) -> some View {
        Menu { actions(icon) } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).fixedSize()
            .accessibilityLabel(word("图标操作", "Icon actions"))
    }

    @ViewBuilder
    private func placement(_ icon: AppStatusIcon?) -> some View {
        let config = store.appStatusGroups
        let inBar = icon?.showsInMenuBar ?? store.appIconVisibility.showsMainIcon
        let inDock = store.showsDockIcon && config.dockID == icon?.id
        let lastBar = !store.showsDockIcon && inBar &&
            (config.icons.filter(\.showsInMenuBar).count + (store.appIconVisibility.showsMainIcon ? 1 : 0) == 1)
        let lastDock = inDock && !config.hasEntry(dock: false)
        Toggle(localization.string(.menuBarEditorShowInMenuBar), isOn: Binding(get: { inBar }, set: { value in
            if let icon { update(icon.id) { $0.showsInMenuBar = value } }
            else { edit { $0.hidesSystemIcon = !value } }
        })).disabled(lastBar)
        Toggle(localization.string(.settingsAppIconShowInDock), isOn: Binding(get: { inDock }, set: { value in
            if value { edit { $0.dockID = icon?.id } }
            store.showsDockIcon = value
        })).disabled(lastDock)
        if lastBar || lastDock {
            Text(word("至少保留一个可见入口", "Keep one visible entry"))
        }
        if inDock {
            Picker(localization.string(.settingsDockIconBackground), selection: $store.dockIconBackgroundPreference) {
                ForEach([DockIconBackgroundPreference.system, .dark, .light], id: \.self) { style in
                    Text(localization.string(style == .system ? .settingsDockIconBackgroundSystem :
                        style == .dark ? .settingsDockIconBackgroundDark : .settingsDockIconBackgroundLight)).tag(style)
                }
            }
        }
    }

    @ViewBuilder
    private func actions(_ icon: AppStatusIcon) -> some View {
        Button(word("编辑图标", "Edit icon")) { selectedIconID = icon.id }
        Button(word("重命名", "Rename")) { draftName = icon.displayName; renaming = icon.id }
        Button(word("复制图标", "Duplicate icon")) {
            edit { _ = $0.createIcon(copying: icon, name: icon.displayName + word(" 副本", " copy")) }
            showHidden = true
        }
        if store.appStatusGroups.icons.count > 1 {
            Menu(word("从其他图标复制", "Copy from another icon")) {
                ForEach(store.appStatusGroups.icons.filter { $0.id != icon.id }) { source in
                    Menu(source.displayName) {
                        ForEach(AppStatusIcon.Part.allCases, id: \.self) { part in
                            Button(partTitle(part)) {
                                confirmEdit(icon, partTitle(part) + " · " + source.displayName) { $0.copy(part, from: source) }
                            }
                        }
                    }
                }
            }
        }
        Menu(word("重置", "Reset")) {
            ForEach(AppStatusIcon.Reset.allCases, id: \.self) { scope in
                Button(resetTitle(scope)) {
                    confirmEdit(icon, resetTitle(scope)) { $0.reset(scope) }
                }
            }
        }
        Divider()
        placement(icon)
        Divider()
        Button(localization.string(.appGroupsClear)) { runtime.clear(iconID: icon.id) }
        Button(localization.string(.appGroupsClearAll)) { runtime.clear() }
        Button(localization.string(.menuBarEditorRemoveIcon), role: .destructive) {
            confirm(.menuBarEditorRemoveIcon, message: icon.displayName) { $0.remove(iconID: icon.id) }
        }.disabled(!store.appStatusGroups.canRemove(icon.id, dock: store.showsDockIcon))
    }

    private func partTitle(_ part: AppStatusIcon.Part) -> String {
        switch part {
        case .appearance: word("图标外观", "Icon appearance")
        case .colors: word("相同应用的颜色", "Matching app colors")
        case .sources: word("图标来源", "Icon sources")
        case .layout: word("面板布局", "Panel layout")
        case .panelAppearance: word("面板外观", "Panel appearance")
        }
    }

    private func resetTitle(_ scope: AppStatusIcon.Reset) -> String {
        switch scope {
        case .sizes: word("重置组件尺寸", "Reset component sizes")
        case .design: word("重置图标设计", "Reset icon design")
        case .panel: word("重置状态面板", "Reset panel")
        case .all: word("重置整个图标", "Reset entire icon")
        }
    }

    private func confirmEdit(_ icon: AppStatusIcon, _ action: String, change: (inout AppStatusIcon) -> Void) {
        var next = store.appStatusGroups
        guard let i = next.icons.firstIndex(of: icon) else { return }
        change(&next.icons[i])
        pending = Pending(action: action, message: word("将覆盖当前设置：", "Replace settings for ") + icon.displayName,
                          original: store.appStatusGroups, next: next)
    }

    private var mainIconOverviewCard: some View {
        let appearance = MenuBarPreviewBackdrop.appearance(isDarkBackground: isDarkPreview) ?? .currentDrawing()
        let isDockTarget = store.showsDockIcon && store.appStatusGroups.dockID == nil
        let mainImageSmall = trioMainIconPreviewImage(appearance: appearance, scale: displayScale)
        let mainImageLarge = trioMainIconPreviewImage(appearance: appearance, scale: displayScale, pointSize: 120)

        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(localization.string(.collectionGroupSystem))
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(.primary)

                if isDockTarget {
                    Text(localization.string(.settingsAppIconPlacementDock))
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

                Color.clear.frame(width: 30, height: 16)
            }
            .lineLimit(1)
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
        .accessibilityLabel(localization.string(.collectionGroupSystem))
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

            Text(icon.displayName).font(.headline)
            Spacer()
            more(icon)
        }
        Picker("", selection: $editingPanel) {
            Text(word("图标设计", "Icon design")).tag(false)
            Text(localization.string(.settingsTabPanel)).tag(true)
        }.pickerStyle(.segmented).labelsHidden()

        if editingPanel {
            panelCustomizationSettings(icon)
            SettingsGroup {
                SettingsRow(title: word("添加面板应用", "Add panel app")) {
                    searchableAddButton(targetIcon: icon, isPresented: $showMemberPicker)
                }
                ForEach(icon.panelMembers) { member in
                    SettingsRow(title: runtime.apps.first { $0.matches(member) }?.name ?? member.id) {
                        Button(localization.string(.menuBarGroupsRemove)) {
                            edit { $0.removePanelApp(member.id, from: icon.id) }
                        }
                    }
                }
            }
        } else {
            designContent(icon, output: output, resolvedSize: resolvedSize)
        }
    }

    @ViewBuilder
    private func designContent(_ icon: AppStatusIcon, output: AppStatusPresentation?, resolvedSize: CGFloat) -> some View {
        SettingsGroup {
            Picker(word("样式", "Style"), selection: Binding(
                get: { icon.style }, set: { style in update(icon.id) { $0.style = style } }
            )) {
                Text(word("圆环", "Ring")).tag(AggregationStyle.ring)
                Text(word("独立图标", "Icon")).tag(AggregationStyle.icon)
                Text(word("纯文字", "Text")).tag(AggregationStyle.text)
                Text(word("图标与文字", "Icon and text")).tag(AggregationStyle.iconAndText)
            }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: .infinity).padding(10)
            if icon.style != .ring && icon.style != .icon {
                SettingsHintRow(text: word("文字使用电量、音量或未读值。未选择时显示名称的前五个字。", "Text shows battery, volume or unread count, otherwise the first five characters of the name."))
            }
        }
        if icon.style == .ring {
            ringEditor(icon, output: output)
                .settingsRowAnchor("appGroups.members")
                .id("appGroups.members")
        } else {
            SettingsGroup("#\(icon.number) · \(localization.string(.menuBarEditorPreview))") {
                HStack(spacing: 20) {
                    AppGroupMagnifiedPreview(
                        scene: output?.scene ?? fallbackScene(for: icon),
                        isDark: isDarkPreview,
                        select: { slot in selectedSlot = slot }
                    )
                    .frame(maxWidth: 176)

                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Text(icon.displayName)
                                .font(.system(size: 16, weight: .bold, design: .monospaced))
                            if store.showsDockIcon && store.appStatusGroups.dockID == icon.id {
                                Text(localization.string(.settingsAppIconPlacementDock))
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
                             + (icon.iconSize == nil ? " (\(localization.string(.collectionGroupSystem)))" : ""))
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

        }

        // Appearance & Layout Group (Icon Size, Peripheral Points, Bottom Activity, Dock)
        SettingsGroup {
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

            if icon.style == .ring {
                SettingsToggleRow(symbol: "circle", title: word("外圈", "Outer ring"),
                    isOn: Binding(get: { icon.showsTrack }, set: { on in update(icon.id) { $0.showsTrack = on } }))
                SettingsToggleRow(symbol: "circle.fill", title: localization.string(.menuBarEditorCenter),
                    isOn: Binding(get: { icon.showsCenter }, set: { on in update(icon.id) { $0.showsCenter = on } }))
            }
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
                        Text(localization.string(.collectionGroupSystem)).tag(false)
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

            if icon.showsUnreadBadge {
                SettingsToggleRow(symbol: "circle.fill", title: word("只显示红点", "Dot only"),
                    isOn: Binding(get: { icon.unreadDotOnly }, set: { on in update(icon.id) { $0.unreadDotOnly = on } }))
            }
        }

        if icon.showsUnreadBadge || icon.bottomSource == .unreadDots || icon.bottomSource == .unreadLength {
            badgeSources(icon)
        }
        if icon.style != .ring {
            slotOptions(icon, showPicker: true)
        }
        scaleSettings(icon, output: output)
        let listed = icon.members.filter { $0.displacedFrom != nil || (icon.style != .ring && $0.position != nil) }
        if icon.style != .ring || !listed.isEmpty {
            SettingsGroup(localization.string(.menuBarGroupsMembers)) {
                ForEach(listed) { member in
                    Button(runtime.apps.first { $0.matches(member) }?.name ?? member.id) {
                        openSlot(member.position ?? 0, app: member.id)
                    }.padding(8)
                }
                if icon.style != .ring {
                    SettingsRow(title: localization.string(.menuBarEditorAdd)) {
                        searchableAddButton(targetIcon: icon, isPresented: $showMemberPicker)
                    }
                }
            }
            .id(icon.style == .ring ? "appGroups.unplaced" : "appGroups.members")
        }
    }

    private func openSlot(_ slot: Int, app: String?) {
        selectedSlot = slot
        editingApp = app
        editingSlot = slot
    }

    private func closeSlot() {
        editingSlot = nil
        editingApp = nil
        showMemberPicker = false
    }

    @ViewBuilder
    private func ringEditor(_ icon: AppStatusIcon, output: AppStatusPresentation?) -> some View {
        let scene = output?.scene ?? fallbackScene(for: icon)
        SettingsGroup {
            RingSlotCanvas(icon: icon, scene: scene, isDark: isDarkPreview, localization: localization,
                           apps: runtime.apps, artwork: runtime.artwork) { slot in
                let members = icon.members.filter { $0.occupies(slot) }
                openSlot(slot, app: members.count == 1 ? members.first?.id : nil)
            } editBottom: {
                pageReveal = .init(target: "appGroups.activity", token: pageReveal.token &+ 1)
            }
            .frame(maxWidth: .infinity)
            .padding(12)
            if output?.hasActiveUnread == true {
                Button(localization.string(.appGroupsClear)) { runtime.clear(iconID: icon.id) }.padding(8)
            }
        }
    }

    private func slotOptions(_ icon: AppStatusIcon, showPicker: Bool) -> some View {
        AggregationSlotEditor(icon: icon, localization: localization, selectedSlot: $selectedSlot,
                              showsPositionPicker: showPicker) { next in
            update(icon.id) { $0 = next }
        }
    }

    @ViewBuilder
    private func slotPage(_ icon: AppStatusIcon, slot: Int) -> some View {
        let output = runtime.presentations.first { $0.id == icon.id }
        let members = icon.members.filter { $0.occupies(slot) }
        let current = icon.members.first { $0.id == editingApp && ($0.occupies(slot) || $0.displacedFrom != nil) }
        HStack {
            Button { closeSlot() } label: {
                Label(localization.string(.commonBack), systemImage: "chevron.left")
            }
            Text(icon.displayName + " · " + slotName(slot, localization)).font(.headline)
            Spacer()
            if current != nil || !members.isEmpty {
                searchableAddButton(targetIcon: icon, isPresented: $showMemberPicker)
            }
        }
        if members.count > 1 {
            SettingsGroup {
                ForEach(members) { member in
                    SettingsRow(title: runtime.apps.first { $0.matches(member) }?.name ?? member.id) {
                        Button { editingApp = member.id } label: {
                            Image(systemName: member.id == editingApp ? "checkmark" : "chevron.right")
                        }.accessibilityLabel(word("编辑", "Edit"))
                    }
                }
            }
        }
        if let member = current ?? (members.count == 1 ? members.first : nil) {
            SettingsGroup {
                memberRow(member, icon: icon, output: output)
            }
            if member.readsBadge {
                SettingsGroup {
                    SettingsHintRow(text: localization.string(.appGroupsDockBadgeHint))
                    if output?.needsBadgePermission == true {
                        badgePermission
                    }
                }
            }
        } else if members.isEmpty {
            AppStatusSearchablePickerPopover(
                targetIcon: icon, listOnly: $listOnly, store: store, runtime: runtime,
                placeholder: searchAppsPlaceholder, localization: localization, fixedPosition: slot
            ) { app, _ in
                addOrMoveApp(app, to: icon, requestedSlot: slot, openCreatedDetail: false)
            }
            .frame(maxWidth: .infinity)
        }
        slotOptions(icon, showPicker: false)
    }

    private var badgePermission: some View {
        SettingsRow(title: localization.string(.appGroupsAccessibility)) {
            Button(localization.string(.appGroupsRequestAccess)) {
                AccessibilityPermission.requestAccessibilityGrant()
            }
            Button(localization.string(.personalPermissionOpen)) { AccessibilityPermission.openSettings() }
        }
    }

    private func badgeSources(_ icon: AppStatusIcon) -> some View {
        SettingsGroup(word("角标来源", "Badge sources")) {
            if runtime.presentations.first(where: { $0.id == icon.id })?.needsBadgePermission == true {
                badgePermission
            }
            ForEach(icon.members.filter(\.readsBadge)) { member in
                SettingsRow(title: runtime.apps.first { $0.matches(member) }?.name ?? member.id) {
                    Button(localization.string(.menuBarGroupsRemove)) {
                        edit { $0.setBadge(false, for: member, in: icon.id) }
                    }
                }
            }
            SettingsRow(title: localization.string(.appGroupsUseDockBadge)) {
                Button(localization.string(.menuBarEditorAdd)) { showBadgePicker = true }
                    .popover(isPresented: $showBadgePicker) {
                        AppStatusSearchablePickerPopover(
                            targetIcon: icon, listOnly: $listOnly, store: store, runtime: runtime,
                            placeholder: searchAppsPlaceholder, localization: localization, badgeOnly: true
                        ) { app, _ in
                            showBadgePicker = false
                            let member = AppStatusMember(id: app.id, team: app.team, position: nil)
                            edit { $0.setBadge(true, for: member, in: icon.id) }
                        }
                    }
            }
        }
    }

    private func panelCustomizationSettings(_ icon: AppStatusIcon) -> some View {
        AppStatusPanelEditor(
            store: store, localization: localization, icon: icon,
            options: Binding(
                get: { store.appStatusGroups.icons.first { $0.id == icon.id }?.resolvedPanel ?? icon.resolvedPanel },
                set: { next in update(icon.id) { $0.updatePanel { $0 = next } } }
            ),
            magnified: Binding(
                get: { icon.showsMagnifiedPreview },
                set: { on in update(icon.id) { $0.showsMagnifiedPreview = on } }
            ),
            selected: $selectedModule
        ).id(icon.id)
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
                let names = output?.rows.filter { $0.member.occupies(slot) }.map(\.name) ?? []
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
                            if let newSlot { openSlot(newSlot, app: member.id) } else { closeSlot() }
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

                    Button {
                        confirm(.menuBarGroupsRemove, message: name) {
                            $0.remove(app: member.id, from: icon.id, confirmed: true)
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

            if let app = discovered {
                if let primary = member.position {
                    Menu(word("同时显示在", "Also display at")) {
                        ForEach((0...icon.pointCount).filter { $0 != primary }, id: \.self) { slot in
                            Toggle(slotName(slot, localization), isOn: Binding(
                                get: { member.occupies(slot) },
                                set: { on in
                                    modify(member.id, in: icon.id) { current in
                                        var extra = current.additionalPositions ?? []
                                        if on { extra.insert(slot) } else { extra.remove(slot) }
                                        current.additionalPositions = extra.isEmpty ? nil : extra
                                    }
                                }
                            ))
                        }
                    }.fixedSize()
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
                    ForEach(app.configurableConditions + (member.readsBadge ? [.attention] : []), id: \.self) { state in
                        let title = state == .attention ? word("未读消息", "Unread messages") : state.title(localization)
                        SettingsRow(title: title) {
                            ColorPicker("", selection: colorBinding(member, icon.id, state), supportsOpacity: false)
                                .labelsHidden()
                                .accessibilityLabel(title)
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
                panelOnly: editingPanel, fixedPosition: editingSlot,
                onSelect: { app, requestedSlot in
                    isPresented.wrappedValue = false
                    addOrMoveApp(app, to: targetIcon, requestedSlot: requestedSlot ?? selectedSlot, openCreatedDetail: targetIcon != nil)
                }
            )
        }
    }

    private func addOrMoveApp(_ app: DiscoveredApp, to targetIcon: AppStatusIcon?, requestedSlot: Int? = nil, openCreatedDetail: Bool) {
        if editingPanel, let targetIcon {
            edit { $0.addPanelApp(.init(id: app.id, team: app.team, position: nil), to: targetIcon.id) }
            return
        }
        let slot: Int?
        if let targetIcon {
            if let requestedSlot {
                slot = requestedSlot < 0 ? nil : requestedSlot
            } else {
                slot = (0...targetIcon.pointCount).first { position in
                    !targetIcon.members.contains { $0.position == position }
                } ?? 0
            }
        } else {
            slot = listOnly ? nil : 0
        }
        let candidate = AppStatusMember(id: app.id, team: app.team, position: slot)
        var next = store.appStatusGroups
        if let targetIcon, let slot {
            guard next.addAtPosition(app, slot: slot, in: targetIcon.id), store.setAppStatusGroups(next) else { return }
            openSlot(slot, app: app.id)
            return
        }
        guard next.bind(candidate, to: targetIcon?.id, supported: app.signals), store.setAppStatusGroups(next) else { return }
        if openCreatedDetail && targetIcon == nil {
            editingPanel = listOnly
            selectedIconID = next.icons.last?.id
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
    var panelOnly = false
    var badgeOnly = false
    var fixedPosition: Int? = nil
    let onSelect: (DiscoveredApp, Int?) -> Void
    @State private var requestedSlot: Int?

    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var scheme
    @State private var query = ""
    @State private var hoveredID: String?

    private var eligibleApps: [DiscoveredApp] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return apps.filter { app in
            if let targetIcon {
                if badgeOnly {
                    if targetIcon.members.contains(where: { $0.id == app.id && $0.readsBadge }) { return false }
                } else if panelOnly {
                    if targetIcon.panelMembers.contains(where: { $0.id == app.id }) { return false }
                } else if let fixedPosition {
                    if targetIcon.members.contains(where: { $0.id == app.id && (!app.matches($0) || $0.occupies(fixedPosition)) }) {
                        return false
                    }
                } else if targetIcon.members.contains(where: { $0.id == app.id && $0.position != nil }) { return false }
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
                } else if let targetIcon, !panelOnly, !badgeOnly, fixedPosition == nil {
                    Picker(localization.string(.appGroupsTitle), selection: $requestedSlot) {
                        Text(localization.string(.menuBarEditorPreview)).tag(Int?.none)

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
                    Text(icon.displayName)
                        .lineLimit(1)
                        .font(.system(size: 13.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(.primary)

                    if isDockTarget {
                        Text(localization.string(.settingsAppIconPlacementDock))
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

                    Color.clear.frame(width: 32, height: 16)
                }
                .lineLimit(1)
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
    var select: ((Int) -> Void)?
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
                .contentShape(Rectangle())
                .onTapGesture(coordinateSpace: .local) { point in
                    guard let aggregate = scene.aggregate, let select else { return }
                    let positions = [AggregateIconGeometry.center] + AggregateIconGeometry.pointCenters(
                        pointCount: aggregate.pointCount, bottomActivity: aggregate.bottomActivity
                    )
                    let scale = image.size.height / AggregateIconGeometry.baseCanvasSize.height
                    let distances = positions.map { hypot($0.x * scale - point.x, $0.y * scale - point.y) }
                    if let slot = distances.indices.min(by: { distances[$0] < distances[$1] }) {
                        select(aggregate.style == .ring ? slot : 0)
                    }
                }
                .padding(8)
                .background(MenuBarPreviewBackdrop(isDarkBackground: isDark, cornerRadius: SettingsMetrics.cardCorner))
                .accessibilityHidden(true)
        }
    }
}

private func swiftUIColor(_ rgba: IconRGBA) -> Color {
    Color(red: rgba.red, green: rgba.green, blue: rgba.blue, opacity: rgba.alpha)
}

/// The editor uses the same Y-down geometry as the rendered ring. Each button
/// has a bounded target so a click in the surrounding whitespace does nothing.
private struct RingSlotCanvas: View {
    let icon: AppStatusIcon
    let scene: IconSceneState
    let isDark: Bool
    let localization: Localization
    let apps: [DiscoveredApp]
    let artwork: [String: AppStatusArtwork]
    let select: (Int) -> Void
    let editBottom: () -> Void
    @Environment(\.displayScale) private var scale
    private let side: CGFloat = 264

    var body: some View {
        let bottom = scene.aggregate?.bottomActivity ?? .hidden
        let centers = [AggregateIconGeometry.center] + AggregateIconGeometry.pointCenters(
            pointCount: icon.pointCount, bottomActivity: bottom
        )
        let unit = side / AggregateIconGeometry.baseCanvasSize.height
        let appearance = MenuBarPreviewBackdrop.appearance(isDarkBackground: isDark) ?? .currentDrawing()
        ZStack(alignment: .topLeading) {
            if let image = StatusIconRenderer.aggregateMenuBarImage(
                scene: scene, height: side, scale: scale, appearance: appearance
            ) {
                Image(nsImage: image).resizable().frame(width: side, height: side)
                    .accessibilityHidden(true)
            }
            ForEach(centers.indices, id: \.self) { slot in
                slotButton(slot)
                    .position(x: centers[slot].x * unit, y: centers[slot].y * unit)
            }
            if bottom != .hidden {
                Button(action: editBottom) {
                    Color.clear.frame(width: 96, height: 32).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(localization.string(.appGroupsBottom))
                .help(localization.string(.appGroupsBottom))
                .position(x: AggregateIconGeometry.center.x * unit,
                          y: (AggregateIconGeometry.center.y + AggregateIconGeometry.bottomArcRadius) * unit)
            }
        }
        .frame(width: side, height: side)
        .padding(8)
        .background(MenuBarPreviewBackdrop(isDarkBackground: isDark, cornerRadius: SettingsMetrics.cardCorner))
    }

    private func rim(_ slot: Int) -> Color {
        if let ring = scene.aggregate {
            if slot == 0, case let .statusDisc(color, _) = ring.center { return swiftUIColor(color) }
            if slot > 0, ring.points.indices.contains(slot - 1),
               case let .filled(color) = ring.points[slot - 1] { return swiftUIColor(color) }
        }
        return .primary.opacity(0.22)
    }

    private func slotButton(_ slot: Int) -> some View {
        let members = icon.members.filter { $0.occupies(slot) }
        let names = members.map { member in apps.first { $0.matches(member) }?.name ?? member.id }
        let metrics = AggregationMetric.allCases.filter { icon.metrics[slot]?.contains($0) == true }
        let labels = names + metrics.map { localization.string($0 == .charging ? .settingsMiddleIconChargingStatus : $0.section.titleKey) }
        let size: CGFloat = slot == 0 ? 72 : 36
        let caption = labels.isEmpty ? localization.string(.menuBarEditorAdd) : labels.joined(separator: ", ")
        let title = slotName(slot, localization) + " · " + caption
        return Button { select(slot) } label: {
            ZStack {
                if labels.isEmpty {
                    Circle().fill(.regularMaterial)
                    Image(systemName: "plus").font(slot == 0 ? .title : .headline)
                } else if let first = members.first, let art = artwork[first.id] {
                    Image(decorative: art.image, scale: scale)
                        .renderingMode(art.isTemplate ? .template : .original)
                        .resizable().scaledToFit().padding(4)
                        .background(.regularMaterial, in: Circle())
                } else {
                    Text(String(caption.prefix(2))).font(.caption.bold())
                        .frame(width: size, height: size).background(.regularMaterial, in: Circle())
                }
                Circle().strokeBorder(rim(slot), lineWidth: labels.isEmpty ? 1 : 3)
                if labels.count > 1 {
                    Text(String(labels.count)).font(.caption2.bold()).foregroundStyle(.white)
                        .padding(4).background(Color.accentColor, in: Circle())
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                }
            }
            .frame(width: size, height: size).contentShape(Circle())
        }
        .buttonStyle(.plain).accessibilityLabel(title).help(title)
    }
}
