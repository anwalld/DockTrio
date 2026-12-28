import AppKit
import ApplicationServices
import Security

enum AppCapability: CaseIterable { case available, permissionRequired, unsupported }

struct DiscoveredApp: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let url: URL
    let team: String?
    let version: String
    let stamp: Date
    let metadataStamp: Date
    let executableStamp: Date
    let executable: String

    /// Only signals eligible for automatic inheritance. Dock badges require explicit opt-in.
    var signals: Set<AppSignal> {
        if id == "io.github.clash-verge-rev.clash-verge-rev", team == "JPH3Z7PPBB" {
            return [.running, .connection]
        }
        return [.running]
    }

    func capability(_ signal: AppSignal, restricted: Bool,
                    trusted: () -> Bool = { AXIsProcessTrusted() }) -> AppCapability {
        if signal == .messages { return trusted() ? .available : .permissionRequired }
        guard signals.contains(signal) else { return .unsupported }
        return signal == .connection && restricted ? .permissionRequired : .available
    }

    var configurableConditions: [AppCondition] {
        signals.contains(.connection) ? [.active, .stopped, .tunnel] : [.active, .stopped]
    }

    func matches(_ member: AppStatusMember) -> Bool {
        member.id == id && member.team == team
    }
}

/// Only the public bundle declaration and signing metadata are inspected.
/// Cache entries never authorize a launch, a permission request or concealment.
actor AppDiscovery {
    static var directories: [URL] {
        ["/Applications", "/Applications/Utilities", "/System/Applications",
         "/System/Applications/Utilities", NSHomeDirectory() + "/Applications"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        }
    }

    /// Excludes internal macOS CoreServices daemons, XPC/Framework helper `.app` bundles
    /// nested inside another app, and `/Library/Apple` system agents from user-facing app pickers.
    static func isUserSelectableApplicationBundle(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        guard path.hasSuffix(".app") else { return false }
        if path.hasPrefix("/System/Library/") || path.hasPrefix("/Library/Apple/") {
            return false
        }
        // Reject helper apps nested inside another bundle (e.g. `Foo.app/Contents/Frameworks/Foo Helper.app`).
        if let range = path.range(of: ".app/Contents/") {
            _ = range
            return false
        }
        if path.contains(".xpc/") || path.contains(".framework/") || path.contains(".appex/") {
            return false
        }
        return true
    }

    private(set) var inspections = 0
    private var index: [URL: DiscoveredApp] = [:]
    private let file: URL?

    init(file: URL? = nil) { self.file = file }

    func scan(directories: [URL], additional: [URL]) -> [DiscoveredApp] {
        if index.isEmpty, let file, let data = try? Data(contentsOf: file),
           let cached = try? JSONDecoder().decode([URL: DiscoveredApp].self, from: data) {
            index = cached
        }
        var installed = Set<String>()
        for directory in directories {
            if let children = try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: nil
            ) {
                // Ignore staging names. Finder can mark an entire parent tree hidden
                // while syncing it, including newly copied application bundles.
                installed.formUnion(children.filter { $0.pathExtension == "app" && !$0.lastPathComponent.hasPrefix(".") }.map(\.path))
            }
        }
        // Retain previously launched portable apps across normal termination, while pruning internal helpers/daemons.
        var urls = installed.union(additional.filter(\.isFileURL).map(\.path))
        urls.formUnion(
            index.keys
                .filter {
                    $0.isFileURL
                        && !directories.contains($0.deletingLastPathComponent())
                        && Self.isUserSelectableApplicationBundle($0)
                }
                .map(\.path)
        )
        var next = [URL: DiscoveredApp]()
        for path in urls where path.hasSuffix(".app") {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            if Task.isCancelled { return [] }
            if let app = inspect(url, cached: index[url]) { next[url] = app }
        }
        // A portable copy must never displace a standard install, even after
        // restarting from the cache. Keep same-tier duplicates ambiguous.
        let installedIDs = Set(next.values.filter { installed.contains($0.url.path) }.map { $0.id.lowercased() })
        next = next.filter { installed.contains($0.key.path) || !installedIDs.contains($0.value.id.lowercased()) }
        if next != index {
            index = next
            if let file, let data = try? JSONEncoder().encode(next) {
                try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                       withIntermediateDirectories: true)
                try? data.write(to: file, options: .atomic)
            }
        }
        // Ambiguous installs never silently take over a binding.
        return Dictionary(grouping: next.values, by: { $0.id.lowercased() }).values.compactMap {
            $0.count == 1 ? $0.first : nil
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func verify(_ app: DiscoveredApp) -> Bool { inspect(app.url, cached: nil) == app }

    private func inspect(_ url: URL, cached: DiscoveredApp?) -> DiscoveredApp? {
        func stampDate(_ item: URL) -> Date? {
            try? FileManager.default.attributesOfItem(atPath: item.path)[.modificationDate] as? Date
        }
        let info = url.appendingPathComponent("Contents/Info.plist")
        let bin = url.appendingPathComponent("Contents/MacOS")
        guard let stamp = stampDate(url), let metadata = stampDate(info) else { return nil }
        if let cached, cached.url == url, cached.stamp == stamp, cached.metadataStamp == metadata,
           stampDate(bin.appendingPathComponent(cached.executable)) == cached.executableStamp {
            return cached
        }
        guard let data = try? Data(contentsOf: info),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let id = dict["CFBundleIdentifier"] as? String, !id.isEmpty,
              let version = dict["CFBundleVersion"] as? String, !version.isEmpty,
              let executable = dict["CFBundleExecutable"] as? String, !executable.contains("/"),
              FileManager.default.isExecutableFile(atPath: bin.appendingPathComponent(executable).path),
              let executableStamp = stampDate(bin.appendingPathComponent(executable)) else { return nil }
        inspections += 1
        var code: SecStaticCode?
        var signing: CFDictionary?
        if SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code {
            SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &signing)
        }
        let team = (signing as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
        let fallbackName = url.deletingPathExtension().lastPathComponent
        let localizedInfo = Bundle(url: url)?.localizedInfoDictionary
        let rawDisplayName = (localizedInfo?["CFBundleDisplayName"] as? String)
            ?? (localizedInfo?["CFBundleName"] as? String)
            ?? (dict["CFBundleDisplayName"] as? String)
            ?? (dict["CFBundleName"] as? String)
        let resolvedName = rawDisplayName?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = (resolvedName?.isEmpty == false) ? resolvedName! : fallbackName
        return DiscoveredApp(id: id, name: displayName, url: url,
                             team: team, version: version, stamp: stamp, metadataStamp: metadata,
                             executableStamp: executableStamp, executable: executable)
    }
}
