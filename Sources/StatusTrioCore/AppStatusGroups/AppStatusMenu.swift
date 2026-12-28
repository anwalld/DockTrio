import AppKit
import Combine
import SwiftUI

extension AppUnreadUnknownReason {
    @MainActor func guidance(_ text: Localization) -> String {
        switch self {
        case .permissionRequired:
            text.string(.appGroupsAccessibility) + " · " + text.string(.appGroupsPermission)
        case .permissionNeedsRelaunch:
            text.string(.appGroupsRelaunch)
        case .sourceExpired:
            text.string(.appGroupsExpired)
        case .unverifiedSemantics:
            text.string(.appGroupsBadgeFormat)
        case .notObserved:
            text.string(.appGroupsBadgeMissing)
        }
    }
}

extension AppStatusRow {
    @MainActor func description(_ text: Localization) -> String {
        guard app != nil else { return text.string(.appGroupsWaiting) }
        guard member.position != nil else { return text.string(.appGroupsListHint) }
        var parts = zip(observationSignals, observations).map { signal, observation in
            if signal == .running { return observation.condition.title(text) }
            let value: String
            if signal == .connection && connectionRestricted {
                value = text.string(.appGroupsPermission)
            } else if observation.condition == .unknown {
                value = text.string(signal == .connection ? .appGroupsTunnelUnknown : .appGroupsUnsupported)
            } else {
                value = observation.condition.title(text)
            }
            return text.string(signal.title) + " · " + value
        }
        if let unread, unread.countsTowardBadge {
            let value: String
            switch unread.evidence {
            case .verifiedCount(let count): value = String(count)
            case .unreadUnknownCount: value = "●"
            case .unknown(let reason): value = reason.guidance(text)
            }
            parts.append(text.string(.appGroupsUnread) + " · " + value)
        } else {
            parts.append(text.string(.appGroupsUnreadOff))
        }
        parts += results.map { $0.observation.condition.title(text) }
        return parts.joined(separator: " · ")
    }
}

extension AppStatusPresentation.Section {
    @MainActor func title(_ text: Localization) -> String {
        let name = id.map { $0 == 0 ? text.string(.menuBarEditorCenter) : "● \($0)" } ?? text.string(.appGroupsList)
        return incomplete ? name + " · " + text.string(.appGroupsIncomplete) : name
    }
}

private extension SystemProtectionAccessKind {
    var titleKey: LocalizationKey {
        switch self {
        case .microphone: .appGroupsMicrophone
        case .accessibilityActivity: .appGroupsAccessibility
        case .eventTap: .appGroupsEventTap
        case .unknownActivity: .appGroupsActivity
        }
    }
}

extension AppStatusPresentation {
    var hasActiveUnread: Bool { (unreadSummary?.badge ?? .none) != .none }

    var needsBadgePermission: Bool {
        unreadSummary?.memberDetails.contains {
            $0.countsTowardBadge && $0.evidence == .unknown(reason: .permissionRequired)
        } == true
    }

    @MainActor func unreadGuidance(_ text: Localization) -> String? {
        guard let summary = unreadSummary else { return text.string(.appGroupsWaiting) }
        let enabled = summary.memberDetails.filter(\.countsTowardBadge)
        guard !enabled.isEmpty else { return text.string(.appGroupsEnableSource) }
        if needsBadgePermission { return AppUnreadUnknownReason.permissionRequired.guidance(text) }
        for member in enabled {
            if case .unknown(let reason) = member.evidence { return reason.guidance(text) }
        }
        return nil
    }

    @MainActor private func unreadValue(_ text: Localization) -> String? {
        guard let summary = unreadSummary else { return nil }
        switch summary.badge {
        case .none:
            guard !summary.hasUnreadableEnabledMembers,
                  summary.memberDetails.contains(where: { $0.countsTowardBadge }) else { return nil }
            return "0"
        case .dot: return "●"
        case .count(let total):
            return summary.hasUnreadableEnabledMembers
                ? "\(total) · " + text.string(.appGroupsIncomplete) : String(total)
        }
    }

    @MainActor func separateUnreadSummary(_ text: Localization) -> String? {
        guard icon.bottomSource != .unreadDots, icon.bottomSource != .unreadLength,
              hasActiveUnread, let value = unreadValue(text) else { return nil }
        return text.string(.appGroupsUnread) + " · " + value
    }

    @MainActor func bottomSummary(_ text: Localization) -> String? {
        let label: LocalizationKey
        let value: String?
        switch icon.bottomSource {
        case .none: return nil
        case .activity:
            label = .appGroupsActivity
            switch activity {
            case .verified(let sources, _): value = String(sources.count)
            case .unavailable(.unsupportedOrMissingState): value = text.string(.appGroupsActivityMissing)
            case .unavailable(.snapshotExpired), .unavailable(.bootSessionMismatch):
                value = text.string(.appGroupsExpired)
            case .unavailable(.malformedState), .unavailable(.readFailed):
                value = text.string(.appGroupsActivityReadFailed)
            }
        case .unreadDots, .unreadLength:
            label = icon.bottomSource == .unreadDots ? .appGroupsUnreadDots : .appGroupsUnreadLength
            value = unreadValue(text) ?? unreadGuidance(text)
        case .battery, .volume:
            label = icon.bottomSource == .battery ? .settingsBottomIndicatorSourceBattery : .settingsBottomIndicatorSourceVolume
            value = bottomPercent.map { "\($0)%" }
        }
        return text.string(label) + " · " + (value ?? text.string(.hardwareDetailUnavailable))
    }

    @MainActor func summary(_ text: Localization) -> String {
        var lines = [text.string(.appGroupsTitle) + " #\(icon.number)"]
        for section in sections {
            lines.append(section.title(text))
            lines += section.rows.map { $0.name + " · " + $0.description(text) }
        }
        if let unread = separateUnreadSummary(text) { lines.append(unread) }
        if let bottom = bottomSummary(text) { lines.append(bottom) }
        return lines.joined(separator: "\n")
    }
}

@MainActor
final class AppStatusMenu: NSObject {
    private let store: SettingsStore
    private let runtime: AppStatusRuntime
    private let text: Localization
    private let provider: any MenuBarStatusBarProviding
    private let settings: () -> Void
    private let dismiss: () -> Void
    private struct RenderKey: Equatable {
        let scene: IconSceneState
        let height: CGFloat
    }

    private var items: [UUID: any MenuBarStatusItemHandle] = [:]
    private var knownIDs: Set<UUID> = []
    private var images: [UUID: RenderKey] = [:]
    private var subscriptions = Set<AnyCancellable>()
    private var panel: AnchoredStatusPanel?
    private var openID: UUID?
    private var dismissMonitor: Any?
    private var localMonitor: Any?
    private let appearance = ApplicationAppearanceObservation()

    init(store: SettingsStore, text: Localization, provider: any MenuBarStatusBarProviding = SystemStatusBar(),
         settings: @escaping () -> Void, dismiss: @escaping () -> Void) {
        self.store = store
        self.runtime = store.appStatusRuntime
        self.text = text
        self.provider = provider
        self.settings = settings
        self.dismiss = dismiss
    }

    func start() {
        guard subscriptions.isEmpty else { return }
        // An empty projection during startup or shutdown does not mean deletion.
        store.$appStatusGroups.map { Set($0.icons.map(\.id)) }.removeDuplicates()
            .sink { [weak self] ids in self?.syncConfiguration(ids) }
            .store(in: &subscriptions)
        runtime.$presentations.combineLatest(store.$iconSize.removeDuplicates())
            .sink { [weak self] outputs, size in self?.sync(outputs, defaultSize: size) }
            .store(in: &subscriptions)
        store.$panelBackgroundStyle.dropFirst().sink { [weak self] style in
            self?.panel?.applyBackgroundStyle(style)
        }.store(in: &subscriptions)
        text.$resolvedLanguage.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in
            guard let self else { return }
            sync(runtime.presentations)
        }.store(in: &subscriptions)
        appearance.start { [weak self] in self?.refreshImages() }
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
            .receive(on: DispatchQueue.main).sink { [weak self] _ in self?.refreshImages() }.store(in: &subscriptions)
    }

    func stop() {
        subscriptions.removeAll()
        appearance.stop()
        panel?.close()
        endPresentation()
        // Releasing the handles on quit must not persist a hidden state.
        items.removeAll()
        images.removeAll()
        knownIDs.removeAll()
    }

    private func refreshImages() {
        images.removeAll()
        sync(runtime.presentations)
    }

    private func syncConfiguration(_ configured: Set<UUID>) {
        for id in knownIDs.subtracting(configured) {
            let marker = "statusTrio.appStatus.\(id.uuidString)"
            for key in store.defaults.dictionaryRepresentation().keys where key.contains(marker) {
                store.defaults.removeObject(forKey: key)
            }
        }
        knownIDs = configured
    }

    func sync(_ outputs: [AppStatusPresentation], defaultSize: Double? = nil) {
        let visible = outputs.filter(\.available)
        let ids = Set(visible.map(\.id))
        for id in Array(items.keys) where !ids.contains(id) {
            if id == openID { panel?.close() }
            items[id]?.autosaveName = nil
            items[id]?.isVisible = false
            items[id] = nil
            images[id] = nil
        }
        for output in visible {
            let id = output.id
            let item = items[id] ?? provider.makeItem()
            if items[id] == nil {
                item.autosaveName = "statusTrio.appStatus.\(id.uuidString)"
                item.hasRemovalBehavior = false
                item.button?.target = self
                item.button?.action = #selector(clicked(_:))
                item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
                items[id] = item
            }
            let summary = output.summary(text)
            item.button?.toolTip = summary
            item.button?.setAccessibilityLabel(summary)
            let targetHeight = output.icon.resolvedIconSize(defaultSize: defaultSize ?? store.iconSize)
            let renderKey = RenderKey(scene: output.scene, height: targetHeight)
            if images[id] != renderKey,
               let image = StatusIconRenderer.aggregateMenuBarImage(
                   scene: output.scene,
                   height: targetHeight,
                   scale: item.button?.window?.backingScaleFactor ?? 2,
                   appearance: item.button?.effectiveAppearance ?? .currentDrawing()
               ) {
                item.image = image
                item.length = image.size.width
                images[id] = renderKey
            }
            if !item.isVisible { item.isVisible = true }
        }
    }

    @objc private func clicked(_ sender: NSStatusBarButton) {
        guard let id = items.first(where: { $0.value.button === sender })?.key,
              let icon = store.appStatusGroups.icons.first(where: { $0.id == id }) else { return }
        let wasOpen = openID == id
        panel?.close()
        if NSApp.currentEvent?.type == .rightMouseUp {
            let menu = NSMenu()
            let remove = menu.addItem(withTitle: text.string(.menuBarGroupsDelete) + " #\(icon.number)…",
                                     action: #selector(confirmRemoval(_:)), keyEquivalent: "")
            remove.target = self
            remove.representedObject = id
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.minY), in: sender)
            return
        }
        guard !wasOpen else { return }
        dismiss()
        let window = AnchoredStatusPanel()
        let view = AppStatusPanel(id: id, runtime: runtime, text: text, settings: { [weak self] in
            self?.panel?.close()
            self?.settings()
        })
        window.installContent(StatusPanelHostingController(rootView: view), backgroundStyle: store.panelBackgroundStyle)
        window.onClose = { [weak self] in self?.endPresentation() }
        panel = window
        openID = id
        window.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        dismissMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in self?.panel?.close() }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            if let self, event.window !== panel, !items.values.contains(where: { $0.button?.window === event.window }) {
                panel?.close()
            }
            return event
        }
    }

    private func endPresentation() {
        if let dismissMonitor { NSEvent.removeMonitor(dismissMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        dismissMonitor = nil
        localMonitor = nil
        panel = nil
        openID = nil
    }

    @objc private func confirmRemoval(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID,
              let icon = store.appStatusGroups.icons.first(where: { $0.id == id }) else { return }
        let alert = NSAlert()
        alert.messageText = text.string(.menuBarGroupsDelete) + " #\(icon.number)?"
        alert.addButton(withTitle: text.string(.settingsTransferCancel))
        alert.addButton(withTitle: text.string(.menuBarGroupsDelete))
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        var config = store.appStatusGroups
        guard config.icons.contains(icon) else { return }
        config.remove(iconID: id)
        store.setAppStatusGroups(config)
    }
}

@MainActor
private struct AppStatusPanel: View {
    let id: UUID
    @ObservedObject var runtime: AppStatusRuntime
    @ObservedObject var text: Localization
    let settings: () -> Void

    var body: some View {
        if let output = runtime.presentations.first(where: { $0.id == id }) {
            VStack(alignment: .leading, spacing: 12) {
                Text(text.string(.appGroupsTitle) + " #\(output.icon.number)").font(.headline)
                shortcuts(output)
                ViewThatFits(in: .vertical) {
                    details(output).fixedSize(horizontal: false, vertical: true)
                    ScrollView { details(output) }.frame(height: 360)
                }
                .frame(maxHeight: 360)
                Divider()
                HStack {
                    Button(text.string(.appGroupsClear)) { runtime.clear(iconID: id) }
                        .disabled(!output.hasActiveUnread)
                    Spacer()
                    Button(text.string(.menuSettings), action: settings)
                }
            }.padding(16).frame(width: 330)
        }
    }

    private func shortcuts(_ output: AppStatusPresentation) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 8) {
                ForEach(output.rows) { row in
                    if let app = row.app {
                        Button { runtime.openApplication(app) } label: {
                            AppStatusMemberGlyph(row: row, artwork: runtime.artwork[app.id], size: 32)
                        }
                        .buttonStyle(.plain)
                        .help(text.string(.appGroupsOpen) + " · " + row.name)
                        .accessibilityLabel(text.string(.appGroupsOpen) + " · " + row.name)
                    }
                }
            }
        }.frame(height: 36)
    }

    private func details(_ output: AppStatusPresentation) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(output.sections) { section in
                VStack(alignment: .leading, spacing: 8) {
                    Text(section.title(text)).font(.headline)
                    ForEach(section.rows) { row in member(row) }
                }
            }
            if let unread = output.separateUnreadSummary(text) {
                Text(unread).font(.headline)
            }
            if let bottom = output.bottomSummary(text) {
                Text(bottom).font(.headline)
                if output.icon.showsActivity, let sources = output.activity.verifiedSources {
                    ForEach(sources) { source in
                        Text(source.displayName + " · " + source.accessKinds.map { text.string($0.titleKey) }.sorted().joined(separator: ", "))
                            .font(.caption)
                    }
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func member(_ row: AppStatusRow) -> some View {
        VStack(alignment: .leading) {
            HStack {
                Button {
                    if let app = row.app { runtime.openApplication(app) }
                } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(row.name).lineLimit(1).truncationMode(.middle)
                            Text(row.description(text)).font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        if row.app != nil {
                            Text(text.string(.appGroupsOpen)).foregroundStyle(Color.accentColor)
                        }
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(row.app == nil)
                if row.unread?.countsTowardBadge == true {
                    Button { runtime.clear(iconID: id, app: row.id) } label: { Image(systemName: "checkmark.circle") }
                        .help(text.string(.appGroupsClear))
                }
            }
            ForEach(row.results) { result in
                Button(result.observation.condition.title(text) + " ✓") { runtime.acknowledge(result.id) }
            }
        }
    }
}


/// The same template and dominant state as the aggregate renderer. A list-only
/// shortcut has no observed state, so its template uses the system foreground.
struct AppStatusMemberGlyph: View {
    let row: AppStatusRow?
    let artwork: AppStatusArtwork?
    let size: CGFloat

    private var tint: Color {
        guard let row, row.member.position != nil, row.dominant.condition != .unknown else { return .primary }
        let value = row.member.color(for: row.dominant.condition)
        return value.isPrimaryAdaptive ? .primary
            : Color(red: value.red, green: value.green, blue: value.blue, opacity: value.alpha)
    }

    var body: some View {
        Group {
            if let artwork {
                Image(decorative: artwork.image, scale: 1)
                    .renderingMode(artwork.isTemplate ? .template : .original)
                    .resizable().interpolation(.high).scaledToFit()
                    .foregroundStyle(tint)
                    .padding(artwork.isTemplate || row?.member.position == nil ? 0 : 2)
                    .overlay {
                        if !artwork.isTemplate, row?.member.position != nil {
                            Circle().strokeBorder(tint, lineWidth: 1)
                        }
                    }
            } else {
                Image(systemName: "app.dashed").resizable().scaledToFit().foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
