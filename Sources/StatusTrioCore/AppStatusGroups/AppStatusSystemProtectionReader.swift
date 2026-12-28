import CoreAudio
import CoreFoundation
import Darwin
import Foundation

/// Live access reported by DisplayInUseState or a running Core Audio input stream.
enum SystemProtectionAccessKind: String, Codable, Equatable, Hashable, Sendable {
    case microphone
    case eventTap
    case accessibilityActivity
    case unknownActivity
}

/// One deduplicated currently active source application.
struct SystemProtectionActiveSource: Codable, Equatable, Hashable, Sendable, Identifiable {
    let identityKey: String
    let bundleIdentifier: String?
    let displayName: String
    let accessKinds: Set<SystemProtectionAccessKind>

    var id: String { identityKey }
}

/// Snapshot of confirmed active applications across the available providers.
///
/// The bottom arc count and the panel detail rows MUST read from the same
/// `SystemProtectionActivitySnapshot` instance so their count and rows never diverge.
enum SystemProtectionActivitySnapshot: Equatable, Sendable {
    /// Verified current active sources (may be empty only when the live table is
    /// valid for the current boot session and confirms zero active clients).
    case verified(sources: [SystemProtectionActiveSource], capturedAtMonotonic: TimeInterval)
    /// Current state cannot be confirmed (older macOS without `DisplayInUseState`,
    /// foreign `bootSessionUUID`, unreadable plist, or expired snapshot).
    /// Must never be rendered as `0`.
    case unavailable(reason: SystemProtectionUnavailableReason)

    var verifiedCount: Int? {
        switch self {
        case .verified(let sources, _):
            return sources.count
        case .unavailable:
            return nil
        }
    }

    var verifiedSources: [SystemProtectionActiveSource]? {
        switch self {
        case .verified(let sources, _):
            return sources
        case .unavailable:
            return nil
        }
    }
}

enum SystemProtectionUnavailableReason: String, Codable, Equatable, Hashable, Sendable {
    case unsupportedOrMissingState
    case malformedState
    case bootSessionMismatch
    case snapshotExpired
    case readFailed
}

/// Pure, read-only decoder and evaluator for macOS 27.3 `com.apple.universalaccess`
/// `DisplayInUseState`. Never invokes `libAccessibility` setters and never modifies
/// `com.apple.universalaccess.plist` or Control Center preferences.
enum SystemProtectionActivityReader {
    /// Freshness window on `CLOCK_MONOTONIC` for timed activities / event-tap assertions
    /// when a client carries no structural live tap or activity entry.
    static let defaultAssertionFreshnessWindow: TimeInterval = 60
    /// Maximum age of a previously captured snapshot before UI treats it as expired.
    static let defaultSnapshotTTL: TimeInterval = 30

    static func currentMonotonicSeconds() -> TimeInterval {
        var ts = timespec()
        guard clock_gettime(CLOCK_MONOTONIC, &ts) == 0 else { return 0 }
        return TimeInterval(ts.tv_sec) + TimeInterval(ts.tv_nsec) / 1_000_000_000
    }

    static func currentBootSessionUUID() -> String? {
        var size: Int = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 1 else {
            return nil
        }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0 else {
            return nil
        }
        if let nul = buffer.firstIndex(of: 0) {
            return String(decoding: buffer[..<nul], as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return String(decoding: buffer, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static var supportsSnapshot: Bool {
        if #available(macOS 14.2, *) { return true }
        return false
    }

    private static var supportsDisplayState: Bool {
        ProcessInfo.processInfo.isOperatingSystemAtLeast(.init(majorVersion: 27, minorVersion: 3, patchVersion: 0))
    }

    static func readLiveSnapshot() -> SystemProtectionActivitySnapshot {
        guard #available(macOS 14.2, *) else { return .unavailable(reason: .unsupportedOrMissingState) }
        let now = currentMonotonicSeconds()
        return mergingInputs(readDisplaySnapshot(), bundles: ActiveAudioInputs.read(), now: now)
    }

    /// A positive observation stands on its own. Zero requires both providers to
    /// confirm inactivity. A missing table on an older OS cannot do that.
    static func mergingInputs(_ display: SystemProtectionActivitySnapshot, bundles: [String]?,
                              now: TimeInterval) -> SystemProtectionActivitySnapshot {
        var sources = display.verifiedSources ?? []
        if sources.isEmpty, bundles?.isEmpty != false {
            if case .unavailable = display { return display }
            return bundles == nil ? .unavailable(reason: .readFailed) : display
        }
        var indices: [String: Int] = [:]
        for (index, source) in sources.enumerated() {
            indices[source.identityKey] = index
        }
        for bundle in (bundles ?? []).sorted() {
            let key = bundleKey(bundle)
            if let index = indices[key] {
                let source = sources[index]
                sources[index] = .init(identityKey: key, bundleIdentifier: source.bundleIdentifier,
                    displayName: source.displayName, accessKinds: source.accessKinds.union([.microphone]))
            } else {
                indices[key] = sources.count
                sources.append(.init(identityKey: key, bundleIdentifier: bundle, displayName: bundle,
                                     accessKinds: [.microphone]))
            }
        }
        let timestamp: TimeInterval
        if case .verified(_, let capturedAt) = display { timestamp = min(now, capturedAt) }
        else { timestamp = now }
        return .verified(sources: sources, capturedAtMonotonic: timestamp)
    }

    /// Read only the sampled key. The decoder validates the session and filters
    /// assertions per client, including valid tables with no active sources.
    private static func readDisplaySnapshot() -> SystemProtectionActivitySnapshot {
        guard supportsDisplayState, let boot = currentBootSessionUUID(),
              let data = CFPreferencesCopyAppValue("DisplayInUseState" as CFString,
                  "com.apple.universalaccess" as CFString) as? Data else {
            return .unavailable(reason: .unsupportedOrMissingState)
        }
        guard let state = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return .unavailable(reason: .malformedState)
        }
        return parseDisplayInUseStateDictionary(state, expectedBootSessionUUID: boot,
                                               nowMonotonic: currentMonotonicSeconds())
    }

    static func parseUniversalAccessPlistData(
        _ plistData: Data,
        expectedBootSessionUUID: String,
        nowMonotonic: TimeInterval,
        freshnessWindow: TimeInterval = defaultAssertionFreshnessWindow
    ) -> SystemProtectionActivitySnapshot {
        guard let root = try? PropertyListSerialization.propertyList(
            from: plistData,
            options: [],
            format: nil
        ) as? [String: Any] else {
            return .unavailable(reason: .malformedState)
        }
        guard let rawDisplayInUse = root["DisplayInUseState"] else {
            return .unavailable(reason: .unsupportedOrMissingState)
        }
        guard let stateData = rawDisplayInUse as? Data,
              let stateDict = try? PropertyListSerialization.propertyList(
                from: stateData,
                options: [],
                format: nil
              ) as? [String: Any] else {
            return .unavailable(reason: .malformedState)
        }
        return parseDisplayInUseStateDictionary(
            stateDict,
            expectedBootSessionUUID: expectedBootSessionUUID,
            nowMonotonic: nowMonotonic,
            freshnessWindow: freshnessWindow
        )
    }

    /// Parses the inner `DisplayInUseState` dictionary.
    ///
    /// Rules enforced from macOS 27.3.1 empirical verification:
    /// 1. `session.bootSessionUUID` must equal `expectedBootSessionUUID`.
    /// 2. Only `clients` entries represent registered client sessions. Historical `usage`
    ///    records (recent usage pairs `{source, target, usage}`) and accessed `targets`
    ///    are strictly ignored so recent/inactive apps and accessed targets never inflate
    ///    the count.
    /// 3. A client is active only if it holds at least one active `taps` entry (whose
    ///    `lastAssertedTime` is within `freshnessWindow` of `nowMonotonic`) or at least
    ///    one active `activities` entry. Authorized-but-idle clients (`activities == []`
    ///    and no fresh `taps`) are excluded.
    /// 4. Multiple taps or multiple activity kinds from the same responsible source app
    ///    deduplicate to **1** source while unioning its `accessKinds`.
    static func parseDisplayInUseStateDictionary(
        _ stateDict: [String: Any],
        expectedBootSessionUUID: String,
        nowMonotonic: TimeInterval,
        freshnessWindow: TimeInterval = defaultAssertionFreshnessWindow
    ) -> SystemProtectionActivitySnapshot {
        guard let session = stateDict["session"] as? [String: Any],
              let bootUUID = session["bootSessionUUID"] as? String else {
            return .unavailable(reason: .malformedState)
        }
        guard bootUUID.caseInsensitiveCompare(expectedBootSessionUUID) == .orderedSame else {
            return .unavailable(reason: .bootSessionMismatch)
        }
        guard let rawClients = stateDict["clients"] as? [[String: Any]] else {
            return .unavailable(reason: .malformedState)
        }

        var mergedByKey: [String: (bundleID: String?, name: String, kinds: Set<SystemProtectionAccessKind>)] = [:]
        var orderedKeys: [String] = []

        for entry in rawClients {
            guard let clientDict = entry["client"] as? [String: Any] else {
                return .unavailable(reason: .malformedState)
            }
            if (clientDict["platformBinary"] as? Bool) == true {
                continue
            }
            let rawResponsible = (clientDict["responsibleIdentityKey"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let rawIdentity = (clientDict["identityKey"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let chosenRaw = (rawResponsible?.isEmpty == false ? rawResponsible : rawIdentity) ?? ""
            let normalized = normalizeIdentity(chosenRaw)
            guard !normalized.key.isEmpty else { return .unavailable(reason: .malformedState) }

            var kinds = Set<SystemProtectionAccessKind>()

            guard let activities = entry["activities"] as? [[String: Any]],
                  let taps = entry["taps"] as? [[String: Any]] else {
                return .unavailable(reason: .malformedState)
            }

            let parsedLastTimed: Double?
            if let rawLastTimed = entry["lastTimedActivityTime"] {
                guard let value = finiteNumericDouble(rawLastTimed) else {
                    return .unavailable(reason: .malformedState)
                }
                parsedLastTimed = value
            } else {
                parsedLastTimed = nil
            }

            let parsedAddedTime: Double?
            if let rawAddedTime = entry["addedTime"] {
                guard let value = finiteNumericDouble(rawAddedTime) else {
                    return .unavailable(reason: .malformedState)
                }
                parsedAddedTime = value
            } else {
                parsedAddedTime = nil
            }

            if !activities.isEmpty {
                let activityIsLive: Bool
                if let lastTimed = parsedLastTimed {
                    activityIsLive = (nowMonotonic - lastTimed) <= freshnessWindow && lastTimed <= nowMonotonic + 5
                } else if let addedTime = parsedAddedTime {
                    activityIsLive = addedTime <= nowMonotonic + 5
                } else {
                    activityIsLive = true
                }
                if activityIsLive {
                    kinds.insert(.accessibilityActivity)
                }
            }

            for tap in taps {
                guard let rawAsserted = tap["lastAssertedTime"],
                      let lastAsserted = finiteNumericDouble(rawAsserted) else {
                    return .unavailable(reason: .malformedState)
                }
                if (nowMonotonic - lastAsserted) <= freshnessWindow && lastAsserted <= nowMonotonic + 5 {
                    kinds.insert(.eventTap)
                }
            }

            guard !kinds.isEmpty else { continue }

            let displayName = ((clientDict["displayName"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines))
                .flatMap { $0.isEmpty ? nil : $0 }
                ?? fallbackName(bundleID: normalized.bundleID, bundlePath: clientDict["bundlePath"] as? String, key: normalized.key)

            if var existing = mergedByKey[normalized.key] {
                existing.kinds.formUnion(kinds)
                if existing.name == existing.bundleID || existing.name.isEmpty {
                    existing.name = displayName
                }
                mergedByKey[normalized.key] = existing
            } else {
                orderedKeys.append(normalized.key)
                mergedByKey[normalized.key] = (normalized.bundleID, displayName, kinds)
            }
        }

        let sources = orderedKeys.compactMap { key -> SystemProtectionActiveSource? in
            guard let item = mergedByKey[key] else { return nil }
            return SystemProtectionActiveSource(
                identityKey: key,
                bundleIdentifier: item.bundleID,
                displayName: item.name,
                accessKinds: item.kinds
            )
        }
        return .verified(sources: sources, capturedAtMonotonic: nowMonotonic)
    }

    /// Validates whether a previously captured snapshot is still fresh at `nowMonotonic`.
    static func validated(
        _ snapshot: SystemProtectionActivitySnapshot,
        nowMonotonic: TimeInterval,
        ttl: TimeInterval = defaultSnapshotTTL
    ) -> SystemProtectionActivitySnapshot {
        switch snapshot {
        case .verified(_, let capturedAt):
            guard nowMonotonic >= capturedAt - 1, (nowMonotonic - capturedAt) <= ttl else {
                return .unavailable(reason: .snapshotExpired)
            }
            return snapshot
        case .unavailable:
            return snapshot
        }
    }

    private static func finiteNumericDouble(_ raw: Any) -> Double? {
        if let number = raw as? NSNumber {
            guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            let value = number.doubleValue
            return value.isFinite ? value : nil
        }
        return nil
    }

    private static func bundleKey(_ id: String) -> String { "bundle:" + id.lowercased() }

    private static func normalizeIdentity(_ raw: String) -> (key: String, bundleID: String?) {
        if raw.hasPrefix("bundle:") {
            let bid = String(raw.dropFirst("bundle:".count))
            return (bid.isEmpty ? "" : bundleKey(bid), bid.isEmpty ? nil : bid)
        }
        if raw.hasPrefix("path:") {
            let path = String(raw.dropFirst("path:".count))
            return (path.isEmpty ? "" : "path:\(path)", nil)
        }
        if raw.contains("."), !raw.hasPrefix("/") { return (bundleKey(raw), raw) }
        return (raw, nil)
    }

    private static func fallbackName(bundleID: String?, bundlePath: String?, key: String) -> String {
        if let bundlePath, !bundlePath.isEmpty {
            let base = URL(fileURLWithPath: bundlePath).deletingPathExtension().lastPathComponent
            if !base.isEmpty { return base }
        }
        return bundleID ?? key
    }
}

/// Metadata only. No device is opened and no audio samples are captured.
enum ActiveAudioInputs {
    static func activeBundles(processes: [AudioObjectID], running: (AudioObjectID) -> UInt32?,
                              identifier: (AudioObjectID) -> String?) -> [String]? {
        var bundles = Set<String>()
        var complete = true
        for process in processes {
            guard let flag = running(process), flag <= 1 else {
                complete = false
                continue
            }
            guard flag == 1 else { continue }
            guard let id = identifier(process)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !id.isEmpty else {
                complete = false
                continue
            }
            bundles.insert(id)
        }
        return bundles.isEmpty && !complete ? nil : Array(bundles)
    }

    @available(macOS 14.2, *)
    static func read() -> [String]? {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var list = address(kAudioHardwarePropertyProcessObjectList)
        var bytes: UInt32 = 0
        let stride = MemoryLayout<AudioObjectID>.stride
        guard AudioObjectGetPropertyDataSize(system, &list, 0, nil, &bytes) == noErr,
              Int(bytes).isMultiple(of: stride) else { return nil }
        guard bytes > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(bytes) / stride)
        var returned = bytes
        let status = ids.withUnsafeMutableBytes { buffer in
            AudioObjectGetPropertyData(system, &list, 0, nil, &returned, buffer.baseAddress!)
        }
        guard status == noErr, returned == bytes else { return nil }
        return activeBundles(processes: ids, running: { process in
            var flag: UInt32 = 0
            guard readProperty(process, kAudioProcessPropertyIsRunningInput, into: &flag) else { return nil }
            return flag
        }, identifier: { process in
            var id: Unmanaged<CFString>?
            guard readProperty(process, kAudioProcessPropertyBundleID, into: &id), let id else { return nil }
            return id.takeRetainedValue() as String
        })
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        .init(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    private static func readProperty<T>(_ process: AudioObjectID, _ selector: AudioObjectPropertySelector,
                                        into value: inout T) -> Bool {
        var property = address(selector)
        var bytes = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutableBytes(of: &value) { buffer in
            AudioObjectGetPropertyData(process, &property, 0, nil, &bytes, buffer.baseAddress!)
        }
        return status == noErr && bytes == UInt32(MemoryLayout<T>.size)
    }
}
