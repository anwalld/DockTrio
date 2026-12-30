import AppKit
import Combine

/// One source owner per application environment. The panel, preview and Dock
/// read immutable projections; opening another surface never starts another probe.
@MainActor
final class AppStatusRuntime: ObservableObject {
    @Published private(set) var apps: [DiscoveredApp] = []
    @Published private(set) var presentations: [AppStatusPresentation] = []
    @Published private(set) var dockScene: IconSceneState?
    var showControlPanel: ((UUID) -> Void)?
    private var config = AppStatusConfiguration()
    private let defaults: UserDefaults
    private let discovery: AppDiscovery
    private let menuItemAction = AppStatusMenuItemAction()
    private var subscriptions = Set<AnyCancellable>()
    private var snapshots: AnyPublisher<StatusSnapshot, Never>?
    private var metricSubscription: AnyCancellable?
    private var metricDemand = Set<AggregationMetric>()
    private var readings: [AggregationMetric: AggregationMetric.Reading] = [:]
    let artworkSource = AppStatusArtworkSource()
    private var artworkTask: Task<Void, Never>?
    private var artworkTargets: [String: DiscoveredApp] = [:]
    @Published private(set) var artwork: [String: AppStatusArtwork] = [:]
    private var watchers = [any DispatchSourceFileSystemObject]()
    private var scanning: Task<Void, Never>?
    private var network: [String: Task<Void, Never>] = [:]
    private var activityTask: Task<Void, Never>?
    private var activity = SystemProtectionActivitySnapshot.unavailable(reason: .unsupportedOrMissingState)
    private var expiration: Task<Void, Never>?
    private var running = Set<URL>()
    private var connectionApps: [String: DiscoveredApp] = [:]
    private var connections: [String: AppCondition] = [:]
    private var restricted = Set<String>()
    private var observations: [String: [AppSignal: AppObservation]] = [:]
    private var sequence: UInt64 = 0
    private var events = AppTaskResults()
    private var badgeMonitor: AppStatusDockBadgeMonitor?
    private var badgeTargets: [String: DiscoveredApp] = [:]
    private var unread: AppUnreadMerger
    private var evidence: [String: AppUnreadEvidence] = [:]
    private static let clearKey = "appStatus.localAcknowledgments"
    private var active = false
    private var dockEnabled = true

    private var visibleIcons: [AppStatusIcon] {
        config.icons.filter { config.isDisplayed($0, dock: dockEnabled) }
    }

    private let tunnelReader: any MihomoTunnelReading
    private let interfaces: @Sendable () -> Set<String>
    private let activityReader: @Sendable () -> SystemProtectionActivitySnapshot
    private let supportsActivitySnapshot: @Sendable () -> Bool

    init(defaults: UserDefaults, tunnelReader: any MihomoTunnelReading = SystemMihomoTunnelClient(),
         interfaces: @escaping @Sendable () -> Set<String> = {
             Set(SystemTunnelInterfaceReader().readTunnelInterfaces())
         },
         activityReader: @escaping @Sendable () -> SystemProtectionActivitySnapshot = {
             SystemProtectionActivityReader.readLiveSnapshot()
         },
         supportsActivitySnapshot: @escaping @Sendable () -> Bool = {
             SystemProtectionActivityReader.supportsSnapshot
         }) {
        self.tunnelReader = tunnelReader
        self.interfaces = interfaces
        self.activityReader = activityReader
        self.supportsActivitySnapshot = supportsActivitySnapshot
        self.defaults = defaults
        let file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "StatusTrio")
            .appendingPathComponent("app-discovery-v2.json")
        discovery = AppDiscovery(file: file)
        if let data = defaults.data(forKey: Self.clearKey),
           let state = try? JSONDecoder().decode(AppUnreadLocalClearState.self, from: data),
           state.schemaVersion == AppUnreadLocalClearState.currentSchemaVersion {
            unread = .init(clearState: state)
        } else {
            unread = .init()
        }
    }

    /// Separates source demand from directory observation so a controlled
    /// inventory can exercise the same subscription lifecycle.
    func bind(to store: SettingsStore, snapshots: AnyPublisher<StatusSnapshot, Never>? = nil) {
        guard !active else { return }
        active = true
        self.snapshots = snapshots
        store.$appStatusGroups.removeDuplicates()
            .combineLatest(store.$appIconVisibility.map(\.showsDockIcon).removeDuplicates())
            .sink { [weak self] config, enabled in
                self?.dockEnabled = enabled
                self?.apply(config)
            }.store(in: &subscriptions)
    }

    func start(store: SettingsStore, snapshots: AnyPublisher<StatusSnapshot, Never>? = nil) {
        guard !active else { return }
        badgeMonitor = AppStatusDockBadgeMonitor()
        bind(to: store, snapshots: snapshots)
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.didWakeNotification] {
            center.publisher(for: name).receive(on: DispatchQueue.main).sink { [weak self] _ in
                self?.refreshWorkspace()
            }.store(in: &subscriptions)
        }
        for url in AppDiscovery.directories {
            let fd = open(url.path, O_EVTONLY)
            guard fd >= 0 else { continue }
            let watcher = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
                eventMask: [.write, .rename, .delete], queue: .main)
            watcher.setEventHandler { [weak self] in self?.refreshWorkspace() }
            watcher.setCancelHandler { close(fd) }
            watcher.resume()
            watchers.append(watcher)
        }
        refreshWorkspace()
    }

    func stop() {
        active = false
        badgeMonitor?.stop()
        badgeMonitor = nil
        badgeTargets = [:]
        subscriptions.removeAll()
        snapshots = nil
        reconcileMetrics([])
        artworkTask?.cancel()
        artworkTask = nil
        artworkTargets.removeAll()
        if !artwork.isEmpty { artwork.removeAll() }
        watchers.forEach { $0.cancel() }
        watchers.removeAll()
        scanning?.cancel()
        scanning = nil
        stopNetwork()
        stopActivity()
        expiration?.cancel()
        expiration = nil
        config = .init()
        observations.removeAll()
        evidence.removeAll()
        events = .init()
        running.removeAll()
        apps = []
        presentations = []
        dockScene = nil
    }

    private func refreshWorkspace() {
        guard active else { return }
        let urls = NSWorkspace.shared.runningApplications.compactMap { app -> URL? in
            guard app.activationPolicy != .prohibited, app.bundleIdentifier != Bundle.main.bundleIdentifier,
                  let url = app.bundleURL, url.isFileURL,
                  AppDiscovery.isUserSelectableApplicationBundle(url) else { return nil }
            return URL(fileURLWithPath: url.path, isDirectory: true)
        }
        running = Set(urls)
        reconcile()
        scanning?.cancel()
        scanning = Task { [weak self, discovery] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            let found = await discovery.scan(directories: AppDiscovery.directories, additional: urls)
            guard !Task.isCancelled, let self, active else { return }
            let current = found.filter { $0.id != Bundle.main.bundleIdentifier && $0.id != "com.lingsmbp.StatusTrio" }
            updateApplications(current, running: running)
        }
    }

    func invokePanelEntry(_ app: DiscoveredApp, in iconID: UUID) async -> AppStatusMenuItemAction.Outcome {
        func isCurrent() -> Bool {
            !Task.isCancelled && active && apps.contains(app) &&
                visibleIcons.first(where: { $0.id == iconID })?.panelMembers.contains(where: { app.matches($0) }) == true
        }
        guard isCurrent(), await discovery.verify(app), isCurrent() else { return .staleTarget }
        let result = await menuItemAction.invoke(app)
        guard isCurrent() else { return .staleTarget }
        if result == .notRunning {
            NSWorkspace.shared.openApplication(at: app.url, configuration: .init()) { _, _ in }
        }
        return result
    }

    func openApplication(_ app: DiscoveredApp) {
        Task { [weak self, discovery] in
            guard await discovery.verify(app), let self, active, apps.contains(app),
                  config.owner(of: app.id)?.members.contains(where: { app.matches($0) }) == true else { return }
            NSWorkspace.shared.openApplication(at: app.url, configuration: .init()) { _, _ in }
        }
    }

    func apply(_ next: AppStatusConfiguration) {
        guard next.isValid else { return }
        for icon in config.icons {
            for member in icon.members {
                guard let target = next.owner(of: member.id),
                      target.members.contains(where: { $0.id == member.id && $0.team == member.team }) else {
                    unread.forgetMember(bundleID: member.id)
                    invalidate(member.id)
                    continue
                }
                if target.id != icon.id && !next.icons.contains(where: {
                    $0.id == icon.id && $0.members.contains { $0.id == member.id }
                }) {
                    unread.migrateMember(bundleID: member.id, from: icon.id, to: target.id)
                }
            }
        }
        config = next
        let retained = Set(visibleIcons.flatMap(\.members).filter {
            $0.readsBadge
        }.map(\.id))
        evidence = evidence.filter { retained.contains($0.key) }
        let tasks = Set(visibleIcons.flatMap(\.members).filter { $0.position != nil && $0.signals.contains(.task) }.map(\.id))
        for event in events.results where !tasks.contains(event.app) { events.acknowledge(event.id) }
        scheduleExpiration()
        persistClears()
        reconcile()
    }

    private func reconcile() {
        let members = visibleIcons.flatMap(\.members).filter { $0.position != nil }
        reconcileArtwork()
        reconcileBadges(visibleIcons.flatMap(\.members))
        // System sources are independent of application installation, including on blank presets.
        let sources = active ? Set(visibleIcons.map(\.bottomSource)) : []
        reconcileMetrics(active ? Set(visibleIcons.flatMap(\.metricDemand)) : [])
        if sources.contains(.activity) && supportsActivitySnapshot() {
            startActivity()
        } else if activityTask != nil {
            stopActivity()
        }
        let targets = apps.filter { app in
            active && running.contains(app.url) && app.signals.contains(.connection)
                && members.contains { app.matches($0) && $0.signals.contains(.connection) }
        }
        reconcileNetwork(Dictionary(uniqueKeysWithValues: targets.map { ($0.id, $0) }))
        publish()
    }

    private func reconcileBadges(_ members: [AppStatusMember]) {
        guard let badgeMonitor else { return }
        let targets = Self.badgeApplications(members: members, apps: apps)
        guard targets != badgeTargets else { return }
        // A replacement may have the same URL. Reset the monitor's dedupe
        // and cancel its in-flight read even when only signing metadata changed.
        badgeMonitor.stop()
        evidence = evidence.filter { targets[$0.key] != nil && targets[$0.key] == badgeTargets[$0.key] }
        badgeTargets = targets
        guard !targets.isEmpty else { return }
        badgeMonitor.reconcile(targets.mapValues { $0.url }) { [weak self] values in
            guard let self, self.active, self.badgeTargets == targets else { return }
            self.applyBadgeSnapshot(values, targets: targets)
        }
    }

    static func badgeApplications(members: [AppStatusMember], apps: [DiscoveredApp]) -> [String: DiscoveredApp] {
        var targets: [String: DiscoveredApp] = [:]
        for member in members where member.readsBadge {
            if let app = apps.first(where: { $0.matches(member) }) { targets[app.id] = app }
        }
        return targets
    }

    private func applyBadgeSnapshot(_ values: [String: AppUnreadEvidence], targets: [String: DiscoveredApp]) {
        var next: [String: AppUnreadEvidence] = [:]
        for id in targets.keys { next[id] = values[id] ?? .unknown(reason: .notObserved) }
        guard next != evidence else { return }
        evidence = next
        unread.reconcileEvidence(byBundle: next, iconMembers: messageMembers)
        persistClears()
        publish()
    }

    private func reconcileMetrics(_ demand: Set<AggregationMetric>) {
        guard demand != metricDemand else { return }
        metricDemand = demand
        metricSubscription = nil
        readings = [:]
        guard !demand.isEmpty, let snapshots else { return }
        metricSubscription = snapshots.map { snapshot in
            Dictionary(uniqueKeysWithValues: demand.map { ($0, $0.reading(snapshot)) })
        }.removeDuplicates().sink { [weak self] values in
            guard let self, self.metricDemand == demand, self.readings != values else { return }
            self.readings = values
            self.publish()
        }
    }

    private func reconcileNetwork(_ targets: [String: DiscoveredApp]) {
        guard connectionApps != targets else { return }
        for (id, app) in connectionApps where targets[id] != app {
            network.removeValue(forKey: id)?.cancel()
            connections[id] = nil
            restricted.remove(id)
        }
        if targets.isEmpty {
            stopNetwork()
            return
        }
        connectionApps = targets
        for (id, app) in targets where network[id] == nil {
            network[id] = Task { [weak self, tunnelReader, interfaces] in
                while !Task.isCancelled {
                    let result = await tunnelReader.readWithAccess()
                    let state = await Self.connection(result.report, interfaces: interfaces)
                    guard !Task.isCancelled, self?.connectionApps[id] == app else { return }
                    self?.recordConnection(state, restricted: result.denied, for: id)
                    try? await Task.sleep(for: .seconds(5))
                }
            }
        }
    }

    private func recordConnection(_ state: AppCondition, restricted denied: Bool, for id: String) {
        guard connections[id] != state || restricted.contains(id) != denied else { return }
        connections[id] = state
        if denied { restricted.insert(id) } else { restricted.remove(id) }
        publish()
    }

    nonisolated static func connection(_ report: MihomoTunnelInfo?,
                                       interfaces: @Sendable () -> Set<String>) async -> AppCondition {
        guard let report, report.isEnabled, report.provider == "Clash Verge" else { return .unknown }
        return interfaces().contains(report.device) ? .tunnel : .unknown
    }

    private func startActivity() {
        guard activityTask == nil else { return }
        let reader = activityReader
        activityTask = Task { [weak self] in
            while !Task.isCancelled {
                let sample = await Task.detached(priority: .utility) {
                    reader()
                }.value
                guard !Task.isCancelled, let self else { return }
                let now = SystemProtectionActivityReader.currentMonotonicSeconds()
                let nextEffective = SystemProtectionActivityReader.validated(sample, nowMonotonic: now)
                let presentationNeedsSync = self.presentations.contains {
                    guard $0.icon.showsActivity else { return false }
                    if case .verified(let old, _) = $0.activity, case .verified(let new, _) = nextEffective {
                        return old != new
                    }
                    return $0.activity != nextEffective
                }
                self.activity = sample
                if presentationNeedsSync {
                    self.publish()
                }
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    private func stopActivity() {
        activityTask?.cancel()
        activityTask = nil
        activity = .unavailable(reason: .unsupportedOrMissingState)
    }

    private func stopNetwork() {
        network.values.forEach { $0.cancel() }
        network.removeAll()
        connectionApps.removeAll()
        connections.removeAll()
        restricted.removeAll()
    }

    private var messageMembers: [UUID: [String]] {
        Dictionary(uniqueKeysWithValues: config.icons.map { icon in
            (icon.id, icon.members.filter { $0.readsBadge }.map(\.id))
        })
    }

    func clear(iconID: UUID? = nil, app: String? = nil) {
        let members = messageMembers
        if let iconID, let app, members[iconID]?.contains(app) == true {
            unread.clearSingleApp(bundleID: app, in: iconID, currentBaseEvidence: evidence[app])
        } else if let iconID, app == nil, let ids = members[iconID] {
            unread.clearWholeIcon(iconID: iconID, memberBundleIDs: ids, currentBaseEvidence: evidence)
        } else if iconID == nil, app == nil {
            unread.clearAllIcons(icons: members, currentBaseEvidence: evidence)
        }
        persistClears()
        publish()
    }

    func finishTask(id: UUID, app: String, outcome: AppCondition, recovery: AppTaskResults.Recovery) {
        guard let member = visibleIcons.flatMap(\.members).first(where: {
            $0.id == app && $0.position != nil && $0.signals.contains(.task)
        }), apps.contains(where: { $0.matches(member) }) else { return }
        sequence &+= 1
        events.finish(id: id, app: app, outcome: .init(condition: outcome, sequence: sequence),
                      recovery: recovery, now: ProcessInfo.processInfo.systemUptime)
        scheduleExpiration()
        publish()
    }

    private func scheduleExpiration() {
        expiration?.cancel()
        expiration = nil
        guard let deadline = events.results.compactMap(\.deadline).min() else { return }
        expiration = Task { [weak self] in
            let now = ProcessInfo.processInfo.systemUptime
            try? await Task.sleep(for: .seconds(max(0, deadline - now)))
            guard !Task.isCancelled, let self else { return }
            events.expire(at: ProcessInfo.processInfo.systemUptime)
            scheduleExpiration()
            publish()
        }
    }

    func acknowledge(_ id: UUID) {
        events.acknowledge(id)
        scheduleExpiration()
        publish()
    }

    /// Called only for a verified adapter, never inferred from a process exit.
    func updateUnread(_ value: AppUnreadEvidence, for app: String) {
        let members = messageMembers
        guard let owner = visibleIcons.first(where: { members[$0.id]?.contains(app) == true }),
              let member = owner.members.first(where: { $0.id == app }),
              apps.contains(where: { $0.matches(member) }) else { return }
        evidence[app] = value
        unread.reconcileEvidence(byBundle: [app: value], iconMembers: [owner.id: [app]])
        persistClears()
        publish()
    }

    private func persistClears() {
        guard unread.clearState != AppUnreadLocalClearState() || defaults.data(forKey: Self.clearKey) != nil else { return }
        if let data = try? JSONEncoder().encode(unread.clearState), data != defaults.data(forKey: Self.clearKey) {
            defaults.set(data, forKey: Self.clearKey)
        }
    }

    private func invalidate(_ app: String) {
        evidence[app] = nil
        observations[app] = nil
        for event in events.results where event.app == app { events.acknowledge(event.id) }
    }

    func updateApplications(_ apps: [DiscoveredApp], running: Set<URL>) {
        if self.apps != apps {
            // A replacement bundle must supply fresh evidence even if its name
            // and bundle ID still match. Local acknowledgment baselines survive.
            let current = Dictionary(uniqueKeysWithValues: apps.map { ($0.id, $0) })
            for previous in self.apps where current[previous.id] != previous {
                invalidate(previous.id)
            }
            scheduleExpiration()
            self.apps = apps
        }
        self.running = running
        reconcile()
    }

    // One bounded load per matched bundle revision, shared by every surface.
    // List-only members also need artwork for their shortcut buttons.
    private func reconcileArtwork() {
        guard active else { return }
        let installed = Dictionary(uniqueKeysWithValues: apps.map { ($0.id, $0) })
        var targets: [String: DiscoveredApp] = [:]
        for member in visibleIcons.flatMap(\.members) {
            if let app = installed[member.id], app.matches(member) { targets[member.id] = app }
        }
        guard targets != artworkTargets else { return }
        artworkTask?.cancel()
        artworkTask = nil
        let retained = artwork.filter { targets[$0.key] != nil && artworkTargets[$0.key] == targets[$0.key] }
        if retained.count != artwork.count { artwork = retained }
        artworkTargets = targets
        let missing = targets.values.filter { retained[$0.id] == nil }
        guard !missing.isEmpty else { return }
        artworkTask = Task { [weak self, artworkSource] in
            let images = await artworkSource.load(missing)
            guard !Task.isCancelled, let self, active, artworkTargets == targets else { return }
            artworkTask = nil
            guard !images.isEmpty else { return }
            artwork.merge(images) { _, new in new }
            publish()
        }
    }

    private func publish() {
        let members = messageMembers
        let installed = Dictionary(uniqueKeysWithValues: apps.map { ($0.id, $0) })
        var fresh: [String: [AppSignal: AppObservation]] = [:]
        sequence &+= 1
        var next: [AppStatusPresentation] = []
        for icon in config.icons {
            let summary = unread.evaluateIcon(iconID: icon.id, orderedMemberBundleIDs: icon.members.map(\.id),
                unreadEnabledBundleIDs: Set(members[icon.id] ?? []), baseEvidence: evidence)
            let rows = zip(icon.members, summary.memberDetails).map { member, detail in
                let app = installed[member.id].flatMap { $0.matches(member) ? $0 : nil }
                var values = [AppObservation]()
                for signal in member.observationSignals {
                    let condition: AppCondition
                    if let app, app.signals.contains(signal) {
                        switch signal {
                        case .running: condition = running.contains(app.url) ? .active : .stopped
                        case .connection: condition = connections[app.id] ?? .unknown
                        case .task, .media, .value, .messages: condition = .unknown
                        }
                    } else { condition = .unknown }
                    let previous = observations[member.id]?[signal]
                    let value = previous.flatMap { $0.condition == condition ? $0 : nil }
                        ?? AppObservation(condition: condition, sequence: sequence)
                    fresh[member.id, default: [:]][signal] = value
                    values.append(value)
                }
                return AppStatusRow(member: member, app: app, observations: values, unread: detail,
                                    results: member.position != nil && member.signals.contains(.task)
                                        ? events.results.filter { $0.app == member.id } : [],
                                    connectionRestricted: member.signals.contains(.connection) && restricted.contains(member.id))
            }
            let activity = icon.showsActivity
                ? SystemProtectionActivityReader.validated(self.activity, nowMonotonic: SystemProtectionActivityReader.currentMonotonicSeconds())
                : .unavailable(reason: .unsupportedOrMissingState)
            let percent: Int? = switch icon.bottomSource {
            case .battery: readings[.battery]?.percent
            case .volume: readings[.volume]?.percent
            default: nil
            }
            let scene = IconPresentationMapper.aggregate(icon: icon, rows: rows, badge: summary.badge,
                                                         activity: activity, bottomPercent: percent, readings: readings) { app in
                self.artwork[app.id]
            }
            next.append(.init(icon: icon, rows: rows, scene: scene, activity: activity,
                              bottomPercent: percent, unreadSummary: summary))
        }
        observations = fresh
        if presentations != next { presentations = next }
        let dock = next.first { $0.id == config.dockID }?.scene
        if dockScene != dock { dockScene = dock }
    }
}
