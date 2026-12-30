import CryptoKit
import Foundation
import Testing
@testable import StatusTrioCore

struct StableReleaseTests {
    private func feed(_ items: String) -> Data {
        Data("""
        <?xml version="1.0" encoding="utf-8"?>
        <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
          <channel>\(items)</channel>
        </rss>
        """.utf8)
    }

    private func item(_ build: Int, preview: Bool = false, signature: Data = Data(repeating: 0, count: 64)) -> String {
        """
        <item>
          \(preview ? "<sparkle:channel>preview</sparkle:channel>" : "")
          <sparkle:version>\(build)</sparkle:version>
          <sparkle:shortVersionString>0.1.\(build)</sparkle:shortVersionString>
          <enclosure url="https://raw.githubusercontent.com/anwalld/DockTrio/main/updates/DockTrio-\(build).zip"
                     length="3" type="application/octet-stream" sparkle:edSignature="\(signature.base64EncodedString())"/>
        </item>
        """
    }

    @Test
    func selectsHighestStableBuildAndNeverFallsBackToPreview() throws {
        let release = try StableRelease.parse(feed(item(9, preview: true) + item(5) + item(2)))
        #expect(release.build == 5)
        #expect(release.version == "0.1.5")
        #expect(throws: StableRelease.Failure.self) {
            try StableRelease.parse(feed(item(9, preview: true)))
        }
    }

    @Test
    func rejectsAmbiguousUntrustedOrMalformedFeeds() {
        let invalid = [
            item(8).replacingOccurrences(of: "/main/", with: "/preview/"),
            item(8).replacingOccurrences(of: "raw.githubusercontent.com", with: "example.org"),
            item(8).replacingOccurrences(of: "DockTrio-8.zip", with: "DockTrio-4.zip"),
            item(8).replacingOccurrences(of: "0.1.8", with: "untrusted text"),
            item(8, signature: Data()),
            item(8) + item(8),
            "<!DOCTYPE x>",
        ]
        for value in invalid {
            #expect(throws: StableRelease.Failure.self) {
                try StableRelease.parse(feed(item(2) + value))
            }
        }
    }

    @Test
    func requiresTheInstalledAppsSigningKeyAndExactArchiveBytes() throws {
        let archive = Data([1, 2, 3])
        let key = Curve25519.Signing.PrivateKey()
        let signature = try key.signature(for: archive)
        let release = try StableRelease.parse(feed(item(2, signature: signature)))
        try release.verify(archive, publicKey: key.publicKey.rawRepresentation)
        #expect(throws: StableRelease.Failure.self) {
            try release.verify(Data([1, 2, 4]), publicKey: key.publicKey.rawRepresentation)
        }
        #expect(throws: StableRelease.Failure.self) {
            try release.verify(archive, publicKey: Curve25519.Signing.PrivateKey().publicKey.rawRepresentation)
        }
    }

    @Test
    func extractedBundleMustBeTheExactStableRelease() throws {
        let release = try StableRelease.parse(feed(item(2)))
        let stable = [
            "CFBundleIdentifier": AppMetadata.dockBundleID,
            "CFBundleShortVersionString": "0.1.2",
            "CFBundleVersion": "2",
            "SUFeedURL": AppMetadata.updateFeed,
            "SUPublicEDKey": "expected",
        ]
        #expect(release.matches(stable, publicKey: "expected"))
        for field in Array(stable.keys) + ["STUpdateChannel", "STDevelopmentCodename"] {
            var changed = stable
            changed[field] = "preview"
            #expect(!release.matches(changed, publicKey: "expected"))
        }
    }
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DOCKTRIO_ROLLBACK_FIXTURE"] != nil))
    func liveStableArchiveExchangesOnlyAnIsolatedPreviewCopy() async throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build", isDirectory: true).resolvingSymlinksInPath()
        let path = try #require(ProcessInfo.processInfo.environment["DOCKTRIO_ROLLBACK_FIXTURE"])
        let fixture = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
        try #require(fixture.path.hasPrefix(root.path + "/"))
        let source = fixture.appendingPathComponent("DockTrio.app", isDirectory: true)
        try #require(source.resolvingSymlinksInPath().path == source.path)
        let files = FileManager.default
        let work = fixture.appendingPathComponent("exchange-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: work, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: work) }
        let host = work.appendingPathComponent("DockTrio.app", isDirectory: true)
        try files.copyItem(at: source, to: host)

        func metadata(_ app: URL) throws -> [String: Any] {
            let plist = try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
            let info = try PropertyListSerialization.propertyList(from: plist, format: nil)
            return try #require(info as? [String: Any])
        }
        let original = try metadata(host)
        try #require(original["STUpdateChannel"] as? String == "preview")
        let key = try #require(original["SUPublicEDKey"] as? String)
        let rawBuild = try #require(original["CFBundleVersion"] as? String)
        let current = try #require(Int(rawBuild))
        let release = try await StableRelease.latest()
        try #require(current > release.build)
        let staged = try await release.stage(publicKey: key, backupRoot: work)
        try #require(staged.resolvingSymlinksInPath().path.hasPrefix(work.path + "/"))
        #expect(throws: StableRelease.Failure.self) {
            try release.install(staged, replacing: host, currentBuild: current + 1)
        }
        let before = try metadata(host)
        #expect(before["CFBundleVersion"] as? String == rawBuild)
        try release.install(staged, replacing: host, currentBuild: current)
        let installed = try metadata(host)
        let backup = try metadata(staged)
        #expect(release.matches(installed, publicKey: key))
        #expect(backup["STUpdateChannel"] as? String == "preview")
        #expect(backup["CFBundleVersion"] as? String == rawBuild)
        print("Isolated signed stable exchange: build \(current) -> \(release.version) (\(release.build)), backup retained and verified.")
    }
}
