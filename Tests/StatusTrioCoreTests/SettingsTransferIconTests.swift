import Foundation
import Testing
@testable import StatusTrioCore

@MainActor
struct SettingsTransferIconTests {
    @Test func singleCopyIsHiddenAndUndoPreservesOtherEdits() throws {
        let suite = "IconTransfer.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(".build/\(suite)")
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let store = SettingsStore(defaults: defaults, systemChargeLimit: { nil })
        let session = SettingsTransferSession(store: store, localization: Localization(defaults: defaults),
                                              backupDirectory: directory)
        var original = AppStatusConfiguration()
        let created = original.createIcon(name: "Mail")
        let id = try #require(created)
        original.dockID = id
        original.icons[0].members = [.init(id: "test.mail", team: "TEAM", position: 0, wantsFolding: true)]
        original.icons[0].panelAppIDs = ["test.mail"]
        original.bind(.init(id: "test.hidden", team: nil, position: 1), to: id)
        original.removePanelApp("test.hidden", from: id)
        original.addPanelApp(.init(id: "test.shortcut", team: nil, position: nil), to: id)
        original.setBadge(true, for: .init(id: "test.badge", team: nil, position: nil), in: id)
        let shortcuts = ["test.mail", "test.shortcut"]
        original.icons[0].setScale(1.1, at: 0)
        original.icons[0].updatePanel { $0.width = 400 }
        #expect(store.setAppStatusGroups(original))
        let data = try session.exportIconData(id)
        for document in [data, try session.exportData()] {
            let text = String(decoding: document, as: UTF8.self)
            #expect(!text.contains("wantsFolding"))
            #expect(!text.contains("statusPanelShortcut"))
            #expect(!text.contains("localAcknowledgments"))
        }
        let preview = try session.stageImport(data, replaceGroups: true)
        let copy = try #require(preview.singleIcon)
        #expect(copy.id != id)
        #expect(copy.displayName == "Mail (2)")
        #expect(!copy.showsInMenuBar)
        #expect(copy.members.first?.wantsFolding == false)
        #expect(copy.panelMembers.map(\.id) == shortcuts)
        #expect(copy.members.first { $0.id == "test.hidden" }?.position == 1)
        #expect(copy.members.first { $0.id == "test.badge" }?.readsBadge == true)
        #expect(copy.centerSizePercentage == nil)
        #expect(copy.scale(at: 0) == 1.1)
        #expect(copy.resolvedPanel.width == 400)
        #expect(store.appStatusGroups == original)
        session.selectGroupReplacement(true)
        let backup = try session.applyImport()
        #expect(FileManager.default.fileExists(atPath: backup.path))
        #expect(store.appStatusGroups.icons == original.icons + [copy])
        #expect(store.appStatusGroups.dockID == id)
        store.iconSize = 22
        try session.undoImport()
        #expect(store.appStatusGroups == original)
        #expect(store.iconSize == 22)

        let mixed = try SettingsTransferDocument(appVersion: "1", preferences: [
            AggregationTransfer.singleKey: SettingsPreferenceCatalog.encodeAppGroups(original),
            "iconSize": .number(30)
        ]).encoded()
        #expect(throws: SettingsTransferError.malformedFile) { try session.stageImport(mixed) }
        #expect(session.preview == nil)
        let full = try SettingsTransferDocument(appVersion: "1", preferences: [
            AppStatusConfiguration.key: SettingsPreferenceCatalog.encodeAppGroups(original)
        ]).encoded()
        let incoming = try session.stageImport(full, replaceGroups: true)
        #expect(incoming.incomingGroups?.icons.first?.members.first?.wantsFolding == false)
        #expect(incoming.incomingGroups?.icons.first?.panelMembers.map(\.id) == shortcuts)
    }

    @Test func preUpgradeBackupPrecedesLegacyRepairAndSurvivesRelaunch() throws {
        let suite = "IconUpgrade.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let legacyKey = MenuBarInstancesPersistence.legacyDefaultsKey
        let original = try JSONEncoder().encode(MenuBarInstancesConfiguration.empty)
        defaults.set(original, forKey: legacyKey)
        defaults.set(19, forKey: SettingsStore.iconSizeDefaultsKey)
        _ = SettingsStore(defaults: defaults, systemChargeLimit: { nil })
        defaults.set(31, forKey: SettingsStore.iconSizeDefaultsKey)
        _ = SettingsStore(defaults: defaults, systemChargeLimit: { nil })
        #expect(AggregationMigrationBackup.restoreBeforeLaunch(in: defaults))
        #expect(defaults.data(forKey: legacyKey) == original)
        #expect(defaults.object(forKey: MenuBarInstancesPersistence.fullDefaultsKey) == nil)
        #expect(defaults.integer(forKey: SettingsStore.iconSizeDefaultsKey) == 19)
    }
}
