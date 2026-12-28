import AppKit
import ApplicationServices
import Combine

/// Reads only Dock badges for the explicitly selected application URLs. A numeric
/// badge is an app-provided count, not evidence of any particular chat contents.
enum AppStatusDockBadgeReader {
    typealias Targets = [String: URL]
    typealias Results = [String: AppUnreadEvidence]

    static func evidence(status: AXError, label: String?) -> AppUnreadEvidence {
        if status == .apiDisabled { return .unknown(reason: .permissionRequired) }
        if status == .noValue { return .verifiedCount(0) }
        guard status == .success, let label else { return .unknown(reason: .notObserved) }
        if label.isEmpty { return .verifiedCount(0) }
        guard label == label.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return .unknown(reason: .unverifiedSemantics)
        }
        return AppDockBadgeSemantics.classify(label, verifiedUnreadLabel: true)
    }

    static func matchingID(_ url: URL, targets: Targets) -> String? {
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost" else { return nil }
        let path = url.standardizedFileURL.path
        var result: String?
        for (id, target) in targets where target.isFileURL && target.standardizedFileURL.path == path {
            guard result == nil else { return nil }
            result = id
        }
        return result
    }

    static func read(_ targets: Targets, pid: pid_t?) -> Results {
        guard !targets.isEmpty, !Task.isCancelled else { return [:] }
        guard AXIsProcessTrusted() else { return targets.mapValues { _ in .unknown(reason: .permissionRequired) } }
        guard let pid, pid > 0 else { return targets.mapValues { _ in .unknown(reason: .notObserved) } }
        let deadline = ContinuousClock.now + .seconds(2)
        return scan(targets, dock: AXUIElementCreateApplication(pid), prepare: { element in
            guard !Task.isCancelled, ContinuousClock.now < deadline else { return .cannotComplete }
            return AXUIElementSetMessagingTimeout(element, 0.15)
        }, attribute: { element, key in
            var value: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(element, key as CFString, &value)
            return (status, value)
        }, trusted: { AXIsProcessTrusted() })
    }

    /// Keep successful readings when another item disappears. A process-wide AX
    /// denial invalidates the entire sample, including items read before revocation.
    static func scan<Element>(_ targets: Targets, dock: Element, prepare: (Element) -> AXError,
                              attribute: (Element, String) -> (AXError, Any?), trusted: () -> Bool) -> Results {
        var denied = false
        func ready(_ element: Element) -> Bool {
            guard !denied else { return false }
            let status = prepare(element)
            if status == .apiDisabled { denied = true }
            return status == .success
        }
        func value(_ element: Element, _ key: String) -> Any? {
            guard !denied else { return nil }
            let (status, raw) = attribute(element, key)
            if status == .apiDisabled { denied = true }
            return status == .success ? raw : nil
        }
        var result = targets.mapValues { _ in AppUnreadEvidence.unknown(reason: .notObserved) }
        var seen = Set<String>()
        let lists = ready(dock) ? value(dock, kAXChildrenAttribute) as? [Element] : nil
        for list in (lists ?? []).prefix(16) {
            guard ready(list), value(list, kAXRoleAttribute) as? String == kAXListRole,
                  let items = value(list, kAXChildrenAttribute) as? [Element] else { continue }
            for item in items.prefix(512) {
                guard ready(item), value(item, kAXSubroleAttribute) as? String == kAXApplicationDockItemSubrole,
                      let raw = value(item, kAXURLAttribute) else { continue }
                // AX bridges URL attributes as CFURL or serialized file URLs.
                let url = raw as? URL ?? (raw as? String).flatMap { URL(string: $0) }
                guard let url, let id = matchingID(url, targets: targets) else { continue }
                guard seen.insert(id).inserted else {
                    result[id] = .unknown(reason: .notObserved)
                    continue
                }
                let (status, label) = attribute(item, "AXStatusLabel")
                if status == .apiDisabled { denied = true }
                result[id] = evidence(status: status, label: label as? String)
            }
        }
        if denied {
            let reason: AppUnreadUnknownReason = trusted() ? .permissionNeedsRelaunch : .permissionRequired
            return targets.mapValues { _ in .unknown(reason: reason) }
        }
        return result
    }
}

/// Serialize AX IPC off the main actor, including when a previous request is cancelled.
private actor DockBadgeWorker {
    func scan(_ targets: AppStatusDockBadgeReader.Targets, pid: pid_t?,
              read: AppStatusDockBadgeMonitor.Read) -> AppStatusDockBadgeReader.Results {
        guard !Task.isCancelled else { return [:] }
        return read(targets, pid)
    }
}

@MainActor
final class AppStatusDockBadgeMonitor {
    typealias Read = @Sendable ([String: URL], pid_t?) -> [String: AppUnreadEvidence]
    private let worker = DockBadgeWorker()
    private let read: Read
    private let interval: Duration
    private var targets: [String: URL] = [:]
    private var deliver: (@MainActor ([String: AppUnreadEvidence]) -> Void)?
    private var last: [String: AppUnreadEvidence]?
    private var task: Task<Void, Never>?
    private var subscriptions = Set<AnyCancellable>()

    init(interval: Duration = .seconds(15), read: @escaping Read = { AppStatusDockBadgeReader.read($0, pid: $1) }) {
        self.interval = interval
        self.read = read
    }

    func reconcile(_ targets: [String: URL], deliver: @escaping @MainActor ([String: AppUnreadEvidence]) -> Void) {
        guard !targets.isEmpty else { stop(); return }
        self.deliver = deliver
        guard self.targets != targets else { return }
        self.targets = targets
        last = nil
        if subscriptions.isEmpty {
            let center = NSWorkspace.shared.notificationCenter
            for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
                center.publisher(for: name).sink { [weak self] notification in
                    guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                          let id = app.bundleIdentifier else { return }
                    Task { @MainActor [weak self] in
                        guard id == "com.apple.dock" || self?.targets[id] != nil else { return }
                        self?.refresh()
                    }
                }.store(in: &subscriptions)
            }
            // Recheck trust when the user returns from System Settings.
            NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
                .sink { [weak self] _ in
                    Task { @MainActor [weak self] in self?.refresh() }
                }.store(in: &subscriptions)
            center.publisher(for: NSWorkspace.didWakeNotification).sink { [weak self] _ in
                Task { @MainActor [weak self] in self?.refresh() }
            }.store(in: &subscriptions)
        }
        refresh()
    }

    // AXStatusLabel has no documented change notification. Re-resolve the Dock
    // process and its transient children on every demand-scoped sample.
    private func refresh() {
        task?.cancel()
        guard !targets.isEmpty else { return }
        task = Task { [weak self, targets, worker, read, interval] in
            while !Task.isCancelled {
                let pid = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock")
                    .first?.processIdentifier
                let next = await worker.scan(targets, pid: pid, read: read)
                guard !Task.isCancelled, self?.targets == targets else { return }
                if self?.last != next {
                    self?.last = next
                    self?.deliver?(next)
                }
                do { try await Task.sleep(for: interval, tolerance: min(interval / 10, .seconds(1))) }
                catch { return }
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        subscriptions.removeAll()
        targets = [:]
        last = nil
        deliver = nil
    }

    deinit { task?.cancel() }
}
