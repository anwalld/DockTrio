import Foundation
import Testing
@testable import StatusTrioCore

struct UpdateChannelTests {
    @Test
    func onlyAnExplicitPreviewChoiceOptsIn() throws {
        let suite = "DockTrioTests.UpdateChannel.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removeTestSuite(named: suite) }

        #expect(UpdateChannel.load(from: defaults) == .stable)
        defaults.set("https://example.org/appcast.xml", forKey: UpdateChannel.defaultsKey)
        #expect(UpdateChannel.load(from: defaults) == .stable)

        UpdateChannel.preview.save(to: defaults)
        #expect(UpdateChannel.load(from: defaults) == .preview)
        UpdateChannel.stable.save(to: defaults)
        #expect(UpdateChannel.load(from: defaults) == .stable)
    }

    @Test
    func channelOnlySwitchesTheDockTrioFeed() {
        let stable = "https://raw.githubusercontent.com/anwalld/DockTrio/main/appcast.xml"
        let preview = "https://raw.githubusercontent.com/anwalld/DockTrio/preview/appcast.xml"
        #expect(UpdateChannel.stable.feedURLString(from: stable) == stable)
        #expect(UpdateChannel.preview.feedURLString(from: stable) == preview)
        #expect(UpdateChannel.stable.allowedChannels.isEmpty)
        #expect(UpdateChannel.preview.allowedChannels == ["preview"])
        let unrelated = UpdateMirrorConfig.authoritativeAppcastURLString
        #expect(UpdateChannel.preview.feedURLString(from: unrelated) == unrelated)
    }

    @MainActor
    @Test
    func channelIsLocalAndCannotBeChangedByImport() throws {
        let descriptor = try #require(SettingsSemanticCatalog.preferences.first { $0.id == "general.updateChannel" })
        #expect(descriptor.storageKey == UpdateChannel.defaultsKey)
        #expect(descriptor.defaultValue == .string("stable"))
        #expect(descriptor.options?.map(\.id) == UpdateChannel.allCases.map(\.rawValue))
        #expect(descriptor.accessPolicy == .uiOnly)
        let imported = SettingsPreferenceCatalog.prepare([UpdateChannel.defaultsKey: .string("preview")])
        #expect(imported.values.isEmpty)
        #expect(imported.warnings.count == 1)
    }
}
