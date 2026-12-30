import CryptoKit
import Darwin
import Foundation
import Security

/// Sparkle forbids downgrades. Only the explicit Return to Stable action uses
/// this path. Normal checks retain Sparkle's version ordering and installer.
struct StableRelease: Sendable, Equatable {
    enum Failure: Error {
        case invalidFeed, invalidArchive, invalidApplication, installationFailed
    }

    let version: String
    let build: Int
    let url: URL
    let size: Int
    let signature: Data

    private static let feed = URL(string: AppMetadata.updateFeed)!

    static func latest() async throws -> Self {
        try parse(await download(feed, limit: 1_048_576))
    }

    /// Fail closed on a malformed stable entry instead of falling back to an
    /// older signed archive. No arbitrary or redirected package URL is trusted.
    static func parse(_ data: Data) throws -> Self {
        guard let text = String(data: data, encoding: .utf8),
              !text.contains("<!DOCTYPE"), !text.contains("<!ENTITY"),
              let root = try XMLDocument(xmlString: text, options: [.nodeLoadExternalEntitiesNever]).rootElement(),
              root.name == "rss", root.elements(forName: "channel").count == 1,
              let channel = root.elements(forName: "channel").first else { throw Failure.invalidFeed }
        var latest: Self?
        var seen = Set<Int>()
        for item in channel.elements(forName: "item") {
            guard item.elements(forName: "sparkle:channel").isEmpty else { continue }
            guard let number = item.elements(forName: "sparkle:version").first?.stringValue,
                  let build = Int(number), build > 0, String(build) == number, seen.insert(build).inserted,
                  let version = item.elements(forName: "sparkle:shortVersionString").first?.stringValue,
                  version.count <= 40, version.wholeMatch(of: /[0-9]+\.[0-9]+\.[0-9]+/) != nil,
                  item.elements(forName: "enclosure").count == 1,
                  let enclosure = item.elements(forName: "enclosure").first,
                  let length = enclosure.attribute(forName: "length")?.stringValue,
                  let size = Int(length), (1...134_217_728).contains(size),
                  let encoded = enclosure.attribute(forName: "sparkle:edSignature")?.stringValue,
                  let signature = Data(base64Encoded: encoded), signature.count == 64 else { throw Failure.invalidFeed }
            let url = feed.deletingLastPathComponent().appendingPathComponent("updates/DockTrio-\(build).zip")
            guard enclosure.attribute(forName: "url")?.stringValue == url.absoluteString else { throw Failure.invalidFeed }
            if build > (latest?.build ?? 0) {
                latest = Self(version: version, build: build, url: url, size: size, signature: signature)
            }
        }
        guard let latest else { throw Failure.invalidFeed }
        return latest
    }

    private static func download(_ url: URL, limit: Int) async throws -> Data {
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 45)
        let (file, response) = try await URLSession.shared.download(for: request)
        defer { try? FileManager.default.removeItem(at: file) }
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.url == url,
              let count = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              count <= limit else { throw Failure.invalidArchive }
        return try Data(contentsOf: file)
    }

    func verify(_ archive: Data, publicKey: Data) throws {
        let key = try Curve25519.Signing.PublicKey(rawRepresentation: publicKey)
        guard archive.count == size, key.isValidSignature(signature, for: archive) else {
            throw Failure.invalidArchive
        }
    }

    func matches(_ info: [String: Any], publicKey: String) -> Bool {
        let channel = info["STUpdateChannel"]
        return (channel == nil || channel as? String == UpdateChannel.stable.rawValue)
            && info["STDevelopmentCodename"] == nil
            && info["CFBundleIdentifier"] as? String == AppMetadata.dockBundleID
            && info["CFBundleVersion"] as? String == String(build)
            && info["CFBundleShortVersionString"] as? String == version
            && info["SUFeedURL"] as? String == AppMetadata.updateFeed
            && info["SUPublicEDKey"] as? String == publicKey
    }

    /// All network, extraction and signature work runs off the main actor.
    /// The directory stays private. The exchange leaves the old app here with
    /// a non-app extension, so Launch Services will not register a second copy.
    func stage(publicKey: String, backupRoot: URL? = nil) async throws -> URL {
        guard let key = Data(base64Encoded: publicKey) else { throw Failure.invalidArchive }
        let archive = try await Self.download(url, limit: size)
        try verify(archive, publicKey: key)
        try Task.checkCancellation()

        let files = FileManager.default
        let support = try backupRoot ?? files.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        ).appendingPathComponent("DockTrio/Backups", isDirectory: true)
        let directory = support.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        do {
            let zip = directory.appendingPathComponent("stable.zip")
            try archive.write(to: zip, options: .withoutOverwriting)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            process.arguments = ["-x", "-k", zip.path, directory.path]
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw Failure.invalidArchive }
            try files.removeItem(at: zip)
            let app = directory.appendingPathComponent("DockTrio.app", isDirectory: true)
            guard try app.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false,
                  let info = try Self.info(at: app), matches(info, publicKey: publicKey),
                  let bundle = Bundle(url: app), bundle.executableArchitectures?.contains(NSNumber(value: CPU_TYPE_ARM64)) == true,
                  let minimum = info["LSMinimumSystemVersion"] as? String,
                  Self.supportsSystem(minimum) else { throw Failure.invalidApplication }
            var code: SecStaticCode?
            let flags = SecCSFlags(rawValue: kSecCSCheckNestedCode | kSecCSStrictValidate | kSecCSCheckAllArchitectures)
            guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
                  SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess else { throw Failure.invalidApplication }
            let staged = directory.appendingPathComponent("DockTrio.backup", isDirectory: true)
            try files.moveItem(at: app, to: staged)
            return staged
        } catch {
            try? files.removeItem(at: directory)
            throw error
        }
    }

    private static func supportsSystem(_ minimum: String) -> Bool {
        let parts = minimum.components(separatedBy: ".").compactMap { Int($0) }
        guard let major = parts.first else { return false }
        return ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(
            majorVersion: major, minorVersion: parts.dropFirst().first ?? 0, patchVersion: parts.dropFirst(2).first ?? 0
        ))
    }

    private static func info(at app: URL) throws -> [String: Any]? {
        let plist = try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        return try PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any]
    }

    /// One atomic same-volume swap. A permissions, filesystem or identity
    /// failure never removes the running copy or changes the selected channel.
    func install(_ staged: URL, replacing host: URL, currentBuild: Int) throws {
        guard build < currentBuild,
              try host.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false,
              let info = try Self.info(at: host),
              info["CFBundleIdentifier"] as? String == AppMetadata.dockBundleID,
              info["CFBundleVersion"] as? String == String(currentBuild),
              info["STUpdateChannel"] as? String == UpdateChannel.preview.rawValue,
              renamex_np(staged.path, host.path, UInt32(RENAME_SWAP)) == 0 else { throw Failure.installationFailed }
    }
}
