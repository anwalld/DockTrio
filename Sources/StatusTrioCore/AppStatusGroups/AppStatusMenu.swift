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
            parts.append(text.string(.appGroupsUnread) + " " + value)
        } else {
            parts.append(text.string(.appGroupsUnreadOff))
        }
        parts += results.map { $0.observation.condition.title(text) }
        return parts.joined(separator: "\n")
    }
}

extension AppStatusPresentation.Section {
    @MainActor func slotTitle(_ text: Localization) -> String {
        id.map { $0 == 0 ? text.string(.menuBarEditorCenter) : "● \($0)" } ?? text.string(.appGroupsList)
    }

    @MainActor func title(_ text: Localization) -> String {
        let name = slotTitle(text)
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
        return text.string(.appGroupsUnread) + " " + value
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
    private let statusStore: SystemStatusStore?
    private let makeInteractivePanel: ((AnyView, AppStatusPanelOptions, StatusPanelLayoutMetrics, @escaping () -> Void) -> AnyView?)?
    private let onInteractivePanelClose: (() -> Void)?
    private let provider: any MenuBarStatusBarProviding
    var releaseDockAnchor: (() -> Void)?
    private var presentedFromDock = false
    var dockAnchor: ((NSPoint) -> (view: NSView, preferredEdge: NSRectEdge, dockInset: NSEdgeInsets))?
    private let settings: () -> Void
    private let dismiss: () -> Void
    private let quit: () -> Void
    private struct RenderKey: Equatable {
        let scene: IconSceneState
        let height: CGFloat
    }

    private var items: [UUID: any MenuBarStatusItemHandle] = [:]
    private var hoverTrackings: [UUID: PopoverHoverTracking] = [:]
    private var knownIDs: Set<UUID> = []
    private var images: [UUID: RenderKey] = [:]
    private var subscriptions = Set<AnyCancellable>()
    private var panel: AnchoredStatusPanel?
    private var openID: UUID?
    private var panelUsesInteractiveSystemSections = false
    private var panelPresentedByHover = false
    private var hoveredID: UUID?
    private var hoverGroupTracker = PopoverHoverGroupTracker()
    private var hoverIntent = PopoverHoverIntent()
    private var hoverTask: Task<Void, Never>?
    private var hoverLocalMonitor: Any?
    private var hoverGlobalMonitor: Any?
    private var dismissMonitor: Any?
    private var localMonitor: Any?
    private let appearance = ApplicationAppearanceObservation()

    init(store: SettingsStore, text: Localization, statusStore: SystemStatusStore? = nil,
         makeInteractivePanel: ((AnyView, AppStatusPanelOptions, StatusPanelLayoutMetrics, @escaping () -> Void) -> AnyView?)? = nil,
         onInteractivePanelClose: (() -> Void)? = nil,
         provider: any MenuBarStatusBarProviding = SystemStatusBar(),
         settings: @escaping () -> Void, dismiss: @escaping () -> Void,
         quit: @escaping () -> Void = { NSApplication.shared.terminate(nil) }) {
        self.store = store
        self.runtime = store.appStatusRuntime
        self.text = text
        self.statusStore = statusStore
        self.makeInteractivePanel = makeInteractivePanel
        self.onInteractivePanelClose = onInteractivePanelClose
        self.provider = provider
        self.settings = settings
        self.dismiss = dismiss
        self.quit = quit
    }

    func start() {
        guard subscriptions.isEmpty else { return }
        runtime.showControlPanel = { [weak self] id in
            guard let self, let item = self.items[id], item.isVisible,
                  let button = item.button, button.window != nil else { return }
            self.dismissPanel()
            self.dismiss()
            self.presentPanel(for: id, anchor: button, byHover: false)
            // Only an explicit Settings command moves keyboard focus. Hover
            // and background presentations must leave the active window alone.
            if NSApp.isActive, self.panel?.canBecomeKey == true { self.panel?.makeKey() }
        }
        // An empty projection during startup or shutdown does not mean deletion.
        store.$appStatusGroups.map { Set($0.icons.map(\.id)) }.removeDuplicates()
            .sink { [weak self] ids in self?.syncConfiguration(ids) }
            .store(in: &subscriptions)
        runtime.$presentations.combineLatest(store.$iconSize.removeDuplicates())
            .sink { [weak self] outputs, size in self?.sync(outputs, defaultSize: size) }
            .store(in: &subscriptions)
        store.$showsPanelOnHover.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.reconcileHoverMonitoring() }
            .store(in: &subscriptions)
        store.$panelBackgroundStyle.dropFirst().sink { [weak self] style in
            guard let self, let openID else { return }
            panel?.applyBackgroundStyle(store.appStatusGroups.icons.first { $0.id == openID }?.panelOptions?.material ?? style)
        }.store(in: &subscriptions)
        text.$resolvedLanguage.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in
            guard let self else { return }
            sync(runtime.presentations)
        }.store(in: &subscriptions)
        appearance.start { [weak self] in self?.refreshImages() }
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
            .receive(on: DispatchQueue.main).sink { [weak self] _ in self?.refreshImages() }.store(in: &subscriptions)
        NotificationCenter.default.publisher(for: StatusItemPlacement.menuBarOrderDidChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] notification in
                guard let self,
                      let positions = notification.userInfo?["positions"] as? [String: Double] else { return }
                for (id, item) in self.items where item.isVisible {
                    let name = "statusTrio.appStatus.\(id.uuidString)"
                    guard let pos = positions[name] else { continue }
                    item.isVisible = false
                    self.store.defaults.set(pos, forKey: StatusItemPlacement.preferredPositionKey(for: name))
                    item.isVisible = true
                }
            }
            .store(in: &subscriptions)
    }

    func stop() {
        runtime.showControlPanel = nil
        subscriptions.removeAll()
        appearance.stop()
        removeHoverMonitoring()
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
        let visible = outputs.filter { $0.icon.showsInMenuBar }
        let ids = Set(visible.map(\.id))
        for id in Array(items.keys) where !ids.contains(id) {
            if id == openID { panel?.close() }
            hoverTrackings.removeValue(forKey: id)?.invalidate()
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
                StatusItemPlacement.track(item.button, as: "group:\(id.uuidString)")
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
        reconcileHoverMonitoring()
    }

    // MARK: - Hover presentation

    private func reconcileHoverMonitoring() {
        guard items.keys.contains(where: { allowsHover($0) }) else {
            removeHoverMonitoring()
            return
        }
        for (id, item) in items where hoverTrackings[id] == nil {
            guard let button = item.button else { continue }
            let tracking = PopoverHoverTracking(view: button)
            tracking.onEnter = { [weak self] in self?.refreshHoverState() }
            tracking.onExit = { [weak self] in self?.refreshHoverState() }
            hoverTrackings[id] = tracking
        }
        if hoverLocalMonitor == nil {
            hoverLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved]) { [weak self] event in
                MainActor.assumeIsolated { self?.refreshHoverState() }
                return event
            }
        }
        if hoverGlobalMonitor == nil {
            hoverGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved]) { [weak self] _ in
                Task { @MainActor [weak self] in self?.refreshHoverState() }
            }
        }
    }

    private func removeHoverMonitoring() {
        cancelHoverTransition()
        hoverGroupTracker.reset()
        hoveredID = nil
        hoverTrackings.values.forEach { $0.invalidate() }
        hoverTrackings.removeAll()
        if let hoverLocalMonitor { NSEvent.removeMonitor(hoverLocalMonitor); self.hoverLocalMonitor = nil }
        if let hoverGlobalMonitor { NSEvent.removeMonitor(hoverGlobalMonitor); self.hoverGlobalMonitor = nil }
    }

    private func buttonFrameOnScreen(for item: any MenuBarStatusItemHandle) -> NSRect? {
        guard let button = item.button, let window = button.window else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    private func allowsHover(_ id: UUID) -> Bool {
        store.appStatusGroups.icons.first { $0.id == id }?.panelOptions?.hover ?? store.showsPanelOnHover
    }

    private func refreshHoverState() {
        let point = NSEvent.mouseLocation
        let buttonFrames = items.compactMap { id, item -> (UUID, NSRect)? in
            guard allowsHover(id) else { return nil }
            return buttonFrameOnScreen(for: item).map { (id, $0) }
        }
        let panelFrames = panel.map { [$0.frame] } ?? []
        let presentation = PopoverHoverPresentation(
            statusItemFrames: buttonFrames.map(\.1),
            panelFrames: panelFrames
        )
        switch hoverGroupTracker.update(inside: presentation.isWithinHoverArea(point)) {
        case .cancelPending:
            cancelHoverTransition()
        case .scheduleHide:
            if panel != nil, panelPresentedByHover {
                scheduleHoverTransition(.hide)
            }
        case .none:
            break
        }
        let targetID = buttonFrames.first { PopoverHoverPresentation.containsInclusive($0.1, point) }?.0
        guard targetID != hoveredID else { return }
        hoveredID = targetID
        if let targetID {
            cancelHoverTransition()
            if panel != nil, panelPresentedByHover {
                if openID != targetID, let button = items[targetID]?.button {
                    presentPanel(for: targetID, anchor: button, byHover: true)
                }
            } else if panel == nil {
                scheduleHoverTransition(.show)
            }
        } else if panel != nil, panelPresentedByHover {
            scheduleHoverTransition(.hide)
        } else {
            cancelHoverTransition()
        }
    }

    private func scheduleHoverTransition(_ transition: PopoverHoverIntent.Transition) {
        hoverTask?.cancel()
        let token = hoverIntent.begin(transition)
        let delay = transition == .show ? PopoverHoverPresentation.showDelay : PopoverHoverPresentation.hideDelay
        hoverTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard let self, !Task.isCancelled, hoverIntent.consume(token) else { return }
            switch transition {
            case .show:
                guard panel == nil, let id = hoveredID, let button = items[id]?.button else { return }
                presentPanel(for: id, anchor: button, byHover: true)
            case .hide:
                guard panel != nil, panelPresentedByHover else { return }
                panel?.close()
            }
        }
    }

    private func cancelHoverTransition() {
        hoverTask?.cancel()
        hoverTask = nil
        hoverIntent.cancel()
    }

    func dismissPanel() {
        cancelHoverTransition()
        panel?.close()
    }

    func openFromDock(_ id: UUID, point: NSPoint) -> Bool {
        guard let icon = store.appStatusGroups.icons.first(where: { $0.id == id }) else { return false }
        dismissPanel()
        dismiss()
        if !performClickAction(icon) {
            guard let anchor = dockAnchor?(point) else { return false }
            presentedFromDock = true
            presentPanel(for: id, anchor: anchor.view, byHover: false,
                         preferredEdge: anchor.preferredEdge, dockInset: anchor.dockInset)
        }
        return true
    }

    private func performClickAction(_ icon: AppStatusIcon) -> Bool {
        let options = icon.resolvedPanel
        switch options.action {
        case .panel, .battery, .wifi, .inputSource, .cpu: return false
        case .mute: statusStore?.toggleMute()
        case .refresh: statusStore?.refreshAll()
        case .settings: settings()
        case .none: break
        case .application:
            guard let app = runtime.presentations.first(where: { $0.id == icon.id })?.rows
                .first(where: { $0.id == options.applicationID })?.app else {
                settings()
                return true
            }
            runtime.openApplication(app)
        }
        return true
    }

    private func presentPanel(for id: UUID, anchor sender: NSView, byHover: Bool,
                              preferredEdge: NSRectEdge = .minY, dockInset: NSEdgeInsets = DockReveal.noInset) {
        guard let icon = store.appStatusGroups.icons.first(where: { $0.id == id }),
              !byHover || allowsHover(id) else { return }
        panel?.close()
        if byHover { dismiss() }
        let window = AnchoredStatusPanel()
        var options = icon.resolvedPanel
        if byHover { options.action = .panel }
        let style = options.material ?? store.panelBackgroundStyle
        let closePanel: () -> Void = { [weak window] in window?.close() }
        if let interactiveRoot = makeInteractivePanel?(
               AnyView(AppStatusPanelHeaderContent(id: id, runtime: runtime, text: text, dismissPanel: closePanel)),
               options,
               window.layoutMetrics,
               closePanel
           ) {
            panelUsesInteractiveSystemSections = true
            window.installContent(StatusPanelHostingController(rootView: interactiveRoot), backgroundStyle: style, contentWidth: options.panelWidth)
        } else {
            panelUsesInteractiveSystemSections = false
            let view = AppStatusPanel(
                id: id,
                runtime: runtime,
                text: text,
                width: options.panelWidth,
                settings: { [weak self] in
                    closePanel()
                    self?.settings()
                },
                quit: quit,
                dismissPanel: closePanel
            )
            window.installContent(StatusPanelHostingController(rootView: view), backgroundStyle: style, contentWidth: options.panelWidth)
        }
        window.onClose = { [weak self] in self?.endPresentation() }
        panel = window
        openID = id
        panelPresentedByHover = byHover
        let reveal = StatusBarController.resolvedRevealStyle(
            byHover ? .hoverDrop : .fade, sideDetailsEnabled: false,
            animation: options.transition ?? store.panelOpenAnimation
        )
        window.show(relativeTo: sender.bounds, of: sender, preferredEdge: preferredEdge,
                    dockInset: dockInset, revealStyle: reveal)
        dismissMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak window] _ in
            Task { @MainActor [weak window] in window?.close() }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            if let self, event.window !== panel, !items.values.contains(where: { $0.button?.window === event.window }) {
                panel?.close()
            }
            return event
        }
    }

    @objc private func clicked(_ sender: NSStatusBarButton) {
        guard let id = items.first(where: { $0.value.button === sender })?.key,
              let icon = store.appStatusGroups.icons.first(where: { $0.id == id }) else { return }
        let wasClickOpen = openID == id && !panelPresentedByHover
        cancelHoverTransition()
        panel?.close()
        if NSApp.currentEvent?.type == .rightMouseUp {
            let menu = NSMenu()
            let manage = menu.addItem(withTitle: text.string(.menuSettings),
                                      action: #selector(openSettings), keyEquivalent: "")
            manage.target = self
            menu.addItem(.separator())
            let remove = menu.addItem(withTitle: text.string(.menuBarEditorRemoveIcon) + " #\(icon.number)…",
                                     action: #selector(confirmRemoval(_:)), keyEquivalent: "")
            remove.target = self
            remove.representedObject = id
            menu.autoenablesItems = false
            remove.isEnabled = store.appStatusGroups.canRemove(id, dock: store.showsDockIcon)
            if !remove.isEnabled {
                remove.title = aggregationText(text, "至少保留一个可见入口", "Keep one visible entry")
            }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.minY), in: sender)
            return
        }
        guard !wasClickOpen else { return }
        dismiss()
        guard !performClickAction(icon) else { return }
        presentPanel(for: id, anchor: sender, byHover: false)
    }

    @objc private func openSettings() { settings() }

    private func endPresentation() {
        if let dismissMonitor { NSEvent.removeMonitor(dismissMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        dismissMonitor = nil
        localMonitor = nil
        panel = nil
        if presentedFromDock {
            presentedFromDock = false
            releaseDockAnchor?()
        }
        openID = nil
        panelPresentedByHover = false
        if panelUsesInteractiveSystemSections {
            panelUsesInteractiveSystemSections = false
            onInteractivePanelClose?()
        }
    }

    @objc private func confirmRemoval(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID,
              let icon = store.appStatusGroups.icons.first(where: { $0.id == id }) else { return }
        let alert = NSAlert()
        alert.messageText = text.string(.menuBarEditorRemoveIcon) + " #\(icon.number)?"
        alert.addButton(withTitle: text.string(.settingsTransferCancel))
        alert.addButton(withTitle: text.string(.menuBarEditorRemoveIcon))
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        var config = store.appStatusGroups
        guard config.icons.contains(icon), config.canRemove(id, dock: store.showsDockIcon) else { return }
        config.remove(iconID: id)
        guard config.hasEntry(dock: store.showsDockIcon) else {
            settings()
            return
        }
        store.setAppStatusGroups(config)
    }
}

@MainActor
private struct AppStatusPanelHeaderContent: View {
    let id: UUID
    @ObservedObject var runtime: AppStatusRuntime
    @ObservedObject var text: Localization
    let dismissPanel: () -> Void
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var colorScheme
    @State private var request: Task<Void, Never>?
    @State private var feedback: (DiscoveredApp, AppStatusMenuItemAction.Outcome)?

    private func invoke(_ row: AppStatusRow) {
        guard let app = row.app, request == nil else { return }
        feedback = nil
        request = Task { @MainActor in
            let result = await runtime.invokePanelEntry(app, in: id)
            guard !Task.isCancelled else { return }
            request = nil
            switch result {
            case .invoked, .notRunning: dismissPanel()
            default: feedback = (app, result)
            }
        }
    }

    private func explanation(_ result: AppStatusMenuItemAction.Outcome) -> String {
        switch result {
        case .permissionRequired:
            aggregationText(text, "要点击菜单栏图标，请在系统设置中允许辅助功能访问。", "Allow Accessibility access in System Settings to click the menu bar icon.")
        case .ambiguous:
            aggregationText(text, "无法确定要点击哪个菜单栏图标。", "More than one app or menu bar icon matches.")
        case .unsupported:
            aggregationText(text, "没有可点击的菜单栏图标。", "No accessible menu bar icon is available.")
        case .staleTarget:
            aggregationText(text, "无法确认应用身份，请重新检查应用。", "Could not verify the app. Check the selected app.")
        case .unconfirmed:
            aggregationText(text, "无法确认点击结果，未重复点击。", "The app did not confirm the click. No retry was sent.")
        case .invoked, .notRunning: ""
        }
    }

    var body: some View {
        if let output = runtime.presentations.first(where: { $0.id == id }) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(output.icon.displayName).font(.headline)
                    Spacer()
                    if output.hasActiveUnread {
                        Button(text.string(.appGroupsClear)) { runtime.clear(iconID: id) }
                            .controlSize(.small)
                    }
                }
                if output.icon.showsMagnifiedPreview {
                    let isDark = colorScheme == .dark
                    let appearance = MenuBarPreviewBackdrop.appearance(isDarkBackground: isDark) ?? .currentDrawing()
                    if let preview = StatusIconRenderer.aggregateMenuBarImage(
                        scene: output.scene,
                        height: 112,
                        scale: displayScale,
                        appearance: appearance
                    ) {
                        HStack {
                            Spacer()
                            Image(nsImage: preview)
                                .resizable()
                                .interpolation(.high)
                                .scaledToFit()
                                .frame(maxHeight: 112)
                                .padding(8)
                                .background(MenuBarPreviewBackdrop(isDarkBackground: isDark, cornerRadius: 10))
                            Spacer()
                        }
                    }
                }
                if let (app, result) = feedback, output.panelRows.contains(where: { $0.app == app }) {
                    HStack {
                        Text(app.name + " · " + explanation(result)).font(.caption)
                            .fixedSize(horizontal: false, vertical: true)
                        if result.offersOpenApplication {
                            Button(text.string(.appGroupsOpen)) {
                                runtime.openApplication(app)
                                dismissPanel()
                            }.controlSize(.small).fixedSize()
                        }
                    }
                }
                let options = output.icon.resolvedPanel
                let display = options.display
                if display == .details {
                    details(output)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: display == .icons ? 40 : 250))], alignment: .leading) {
                        ForEach(output.panelRows) { row in
                            Button {
                                invoke(row)
                            } label: {
                                HStack {
                                    AppStatusMemberGlyph(row: row, artwork: runtime.artwork[row.id], size: 28)
                                    if display == .list {
                                        Text(row.name).lineLimit(1)
                                        Spacer()
                                    }
                                }.contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).disabled(row.app == nil || request != nil)
                            .accessibilityLabel(row.name).help(row.name)
                        }
                    }
                }
                if options.sections.isEmpty {
                    ForEach(options.visibleModules) { item in
                        if item.kind == "title" { Text(item.title).font(.headline) }
                        if item.kind == "divider" { Divider() }
                    }
                }
            }
            .onDisappear {
                request?.cancel()
                request = nil
            }
            .fontWeight(output.icon.panelOptions?.bold == true ? .bold : nil)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func details(_ output: AppStatusPresentation) -> some View {
        ForEach(output.panelSections) { section in
            VStack(alignment: .leading, spacing: 8) {
                Text(section.slotTitle(text)).font(.headline)
                ForEach(section.rows) { row in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .center, spacing: 10) {
                            Button {
                                invoke(row)
                            } label: {
                                HStack(alignment: .center, spacing: 10) {
                                    AppStatusMemberGlyph(
                                        row: row,
                                        artwork: row.app.flatMap { runtime.artwork[$0.id] },
                                        size: 26
                                    )
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(row.name).lineLimit(1).truncationMode(.middle)
                                        Text(row.description(text)).font(.caption).foregroundStyle(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    Spacer(minLength: 8)
                                    if row.app != nil {
                                        Text(aggregationText(text, "打开", "Open"))
                                            .foregroundStyle(Color.accentColor)
                                            .fixedSize()
                                    }
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain).disabled(row.app == nil || request != nil)

                            if row.unread?.countsTowardBadge == true {
                                Button { runtime.clear(iconID: id, app: row.id) } label: {
                                    Image(systemName: "checkmark.circle")
                                }
                                .buttonStyle(.plain)
                                .frame(width: 18, height: 18)
                                .help(text.string(.appGroupsClear))
                            } else {
                                Color.clear.frame(width: 18, height: 18)
                            }
                        }
                        ForEach(row.results) { result in
                            Button(result.observation.condition.title(text) + " ✓") { runtime.acknowledge(result.id) }
                        }
                    }
                }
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
    }
}

@MainActor
private struct AppStatusPanel: View {
    let id: UUID
    @ObservedObject var runtime: AppStatusRuntime
    @ObservedObject var text: Localization
    let width: CGFloat
    let settings: () -> Void
    let quit: () -> Void
    let dismissPanel: () -> Void

    var body: some View {
        if runtime.presentations.contains(where: { $0.id == id }) {
            VStack(alignment: .leading, spacing: 12) {
                ViewThatFits(in: .vertical) {
                    AppStatusPanelHeaderContent(id: id, runtime: runtime, text: text, dismissPanel: dismissPanel)
                        .fixedSize(horizontal: false, vertical: true)
                    ScrollView { AppStatusPanelHeaderContent(id: id, runtime: runtime, text: text, dismissPanel: dismissPanel) }
                        .frame(height: 360)
                }
                .frame(maxHeight: 360)
                Divider()
                PopoverFooterView(
                    openSettings: settings,
                    quit: quit,
                    dismissPanel: dismissPanel
                )
                .environmentObject(text)
            }.padding(16).frame(width: width)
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
        let value = row.displayColor(for: row.dominant.condition)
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
