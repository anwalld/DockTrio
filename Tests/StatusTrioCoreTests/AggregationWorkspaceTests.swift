import Foundation
import Testing
@testable import StatusTrioCore

struct AggregationWorkspaceTests {
    @Test func shrinkingPreservesRepeatedPositions() {
        var config = AppStatusConfiguration()
        config.createIcon()
        config.icons[0].members = [.init(id: "chat", team: nil, position: 4, additionalPositions: [0, 2])]
        config.icons[0].resize(to: 1)
        #expect(config.icons[0].members[0].position == 0)
        config.icons[0].resize(to: 4)
        #expect(config.icons[0].members[0].additionalPositions == [2, 4])
        #expect(config.isValid)
    }

    @Test func lastEntryAndHiddenDuplicate() throws {
        var config = AppStatusConfiguration()
        #expect(config.hasEntry(dock: false))
        config.hidesSystemIcon = true
        #expect(!config.hasEntry(dock: false))
        #expect(config.hasEntry(dock: true))
        let created = config.createIcon(name: "Travel", bottom: .battery, sections: [.bluetooth])
        let first = try #require(created)
        #expect(config.hasEntry(dock: false))
        config.icons[0].style = .iconAndText
        config.icons[0].showsTrack = false
        let duplicate = config.createIcon(copying: config.icons[0])
        #expect(duplicate != first)
        #expect(!config.icons[1].showsInMenuBar)
        #expect(config.icons[1].resolvedPanel.sections == [.bluetooth])
        #expect(config.icons[1].style == .iconAndText)
        #expect(!config.icons[1].showsTrack)
        #expect(config.isValid)
        let data = try JSONEncoder().encode(config)
        #expect(AppStatusConfiguration.decode(data) == config)
        #expect(!config.canRemove(first, dock: false))
        config.dockID = first
        #expect(!config.canRemove(first, dock: true))
        config.dockID = duplicate
        #expect(config.canRemove(first, dock: true))
        config.remove(iconID: first)
        #expect(!config.hasEntry(dock: false))
        config.dockID = duplicate
        #expect(config.isDisplayed(config.icons[0], dock: true))
        #expect(!config.isDisplayed(config.icons[0], dock: false))
    }

    @Test func legacyStylesPersistButRenderTheSameAggregateRing() throws {
        var config = AppStatusConfiguration()
        config.createIcon(bottom: .volume)
        var icon = config.icons[0]
        var scenes = Set<AggregateIconSceneState>()
        for style in AggregationStyle.allCases {
            icon.style = style
            let scene = IconPresentationMapper.aggregate(icon: icon, rows: [], badge: .none,
                activity: .unavailable(reason: .unsupportedOrMissingState), bottomPercent: 49)
            let aggregate = try #require(scene.aggregate)
            #expect(aggregate.style == .ring)
            #expect(aggregate.bottomActivity == .metric(percent: 49))
            #expect(icon.style == style)
            scenes.insert(aggregate)
        }
        #expect(scenes.count == 1)
    }

    @MainActor @Test func dockOnlySurvivesRestartAndRejectsAnUnreachableImport() throws {
        let name = "Workspace.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = SettingsStore(defaults: defaults, systemChargeLimit: { nil })
        var config = AppStatusConfiguration()
        config.hidesSystemIcon = true
        #expect(!store.setAppStatusGroups(config))
        store.showsDockIcon = true
        #expect(store.setAppStatusGroups(config))
        let restored = SettingsStore(defaults: defaults, systemChargeLimit: { nil })
        #expect(!restored.appIconVisibility.showsMainIcon)
        restored.showsDockIcon = false
        #expect(restored.showsDockIcon)
        let session = SettingsTransferSession(store: restored, localization: Localization(defaults: defaults))
        let document = SettingsTransferDocument(appVersion: "0.1.1", preferences: [
            "showsDockIcon": .bool(false), AppStatusConfiguration.key: SettingsPreferenceCatalog.encodeAppGroups(config)
        ])
        _ = try session.stageImport(document.encoded(), replaceGroups: true)
        #expect(throws: SettingsTransferError.self) { try session.applyImport() }
        #expect(restored.showsDockIcon)
        config.hidesSystemIcon = false
        SettingsPreferenceCatalog.apply(["showsDockIcon": .bool(false),
            AppStatusConfiguration.key: SettingsPreferenceCatalog.encodeAppGroups(config)], to: restored)
        #expect(restored.appIconVisibility.showsMainIcon)
        #expect(!restored.showsDockIcon)
    }
}

extension AggregationWorkspaceTests {
    @Test func selectiveCopyAndResetKeepIdentityAndPanelMembership() throws {
        var config = AppStatusConfiguration()
        config.createIcon(name: "Work", bottom: .battery, sections: [.battery])
        config.createIcon(name: "Personal", sections: [.volume])
        var source = config.icons[0]
        var destination = config.icons[1]
        let id = destination.id
        destination.showsInMenuBar = false
        destination.members = [.init(id: "chat", team: nil, position: 0)]
        destination.panelAppIDs = ["chat"]
        source.updatePanel { $0.width = 442 }
        source.members = [.init(id: "code", team: nil, position: 1, wantsFolding: true)]
        source.panelAppIDs = ["code"]
        destination.copy(.panelAppearance, from: source)
        #expect(destination.resolvedPanel.panelWidth == 442)
        #expect(destination.resolvedPanel.sections == [.volume])
        #expect(destination.members[0].position == 0)
        destination.copy(.sources, from: source)
        #expect(destination.members.first?.id == "code")
        #expect(destination.members.first?.wantsFolding == false)
        #expect(destination.panelMembers.map(\.id) == ["chat"])
        destination.reset(.design)
        #expect(destination.panelMembers.map(\.id) == ["chat"])
        #expect(destination.resolvedPanel.sections == [.volume])
        destination.reset(.all)
        #expect(destination.members.isEmpty)
        #expect(destination.resolvedPanel.sections.isEmpty)
        #expect(destination.id == id)
        #expect(destination.name == "Personal")
        #expect(!destination.showsInMenuBar)
    }
}

extension AggregationWorkspaceTests {
    @Test func standaloneBadgeIsExplicitAndSurvivesRemovingPanelShortcut() throws {
        var config = AppStatusConfiguration()
        config.createIcon()
        let id = config.icons[0].id
        let chat = AppStatusMember(id: "chat", team: nil, position: nil, signals: [.messages])
        #expect(!chat.readsBadge)
        config.setBadge(true, for: chat, in: id)
        #expect(config.icons[0].panelMembers.isEmpty)
        #expect(config.icons[0].members.first?.readsBadge == true)
        config.addPanelApp(chat, to: id)
        config.removePanelApp(chat.id, from: id)
        #expect(config.icons[0].members.first?.readsBadge == true)
        config.setBadge(false, for: chat, in: id)
        #expect(config.icons[0].members.isEmpty)
    }

    @Test func wholeCopyKeepsHiddenSourcesAndPanelResetRestoresIconDefaults() throws {
        var config = AppStatusConfiguration()
        config.createIcon()
        let id = config.icons[0].id
        let chat = AppStatusMember(id: "chat", team: nil, position: 2)
        let mail = AppStatusMember(id: "mail", team: nil, position: nil)
        let badge = AppStatusMember(id: "badge", team: nil, position: nil)
        config.bind(chat, to: id)
        config.addPanelApp(mail, to: id)
        config.setBadge(true, for: badge, in: id)
        config.removePanelApp(chat.id, from: id)
        config.createIcon(copying: config.icons[0])
        #expect(config.icons[1].panelMembers == [mail])
        #expect(config.icons[1].members == config.icons[0].members)
        config.icons[1].reset(.panel)
        #expect(config.icons[1].panelMembers == [chat])
        #expect(config.icons[1].members.map(\.id) == ["chat", "badge"])
        #expect(config.icons[1].members.last?.readsBadge == true)
        #expect(config.icons[0].panelMembers == [mail])
        config.icons[1].reset(.all)
        #expect(config.icons[1].members.isEmpty)
        #expect(config.icons[1].panelMembers.isEmpty)
        #expect(config.isValid)
    }

    @Test func badgeOnlyBecomesAnIconSourceThenReturnsToIndependentBadge() {
        var config = AppStatusConfiguration()
        config.createIcon()
        let id = config.icons[0].id
        let app = AppStatusMember(id: "chat", team: nil, position: 1)
        config.setBadge(true, for: app, in: id)
        #expect(config.icons[0].panelMembers.isEmpty)
        config.bind(app, to: id)
        #expect(config.icons[0].panelMembers.map(\.id) == [app.id])
        config.removePanelApp(app.id, from: id)
        config.remove(app: app.id, from: id, confirmed: true)
        #expect(config.icons[0].panelMembers.isEmpty)
        #expect(config.icons[0].members.first?.position == nil)
        #expect(config.icons[0].members.first?.readsBadge == true)
        config.setBadge(false, for: app, in: id)
        #expect(config.icons[0].members.isEmpty)
    }

    @Test func multiplePositionsRetainOneIdentity() throws {
        var config = AppStatusConfiguration()
        config.createIcon()
        config.icons[0].members = [.init(id: "chat", team: nil, position: 0, additionalPositions: [1, 3])]
        let data = try JSONEncoder().encode(config)
        let restored = try #require(AppStatusConfiguration.decode(data))
        let member = restored.icons[0].members[0]
        #expect(member.occupies(0) && member.occupies(1) && member.occupies(3))
        #expect(!member.occupies(2))
        config.icons[0].members[0].additionalPositions = [7]
        #expect(!config.isValid)
    }
}

extension AggregationWorkspaceTests {
    @Test func systemMetricsAndPriorityFlowThroughBothSurfaces() throws {
        var config = AppStatusConfiguration()
        config.createIcon()
        config.icons[0].metrics = [0: [.battery], 1: [.network, .volume]]
        let data = try JSONEncoder().encode(config)
        #expect(AppStatusConfiguration.decode(data) == config)
        var icon = config.icons[0]
        #expect(icon.metricDemand == [.network, .battery, .volume])
        func scene(_ value: AppStatusIcon) -> AggregateIconSceneState? {
            IconPresentationMapper.aggregate(icon: value, rows: [], badge: .none,
                activity: .unavailable(reason: .unsupportedOrMissingState),
                readings: [.network: .init(state: .error), .battery: .init(state: .active, percent: 47),
                           .volume: .init(state: .active, percent: 90)]).aggregate
        }
        #expect(scene(icon)?.centerPercent == 47)
        #expect(scene(icon)?.points.first == .filled(color: AppCondition.error.color))
        icon.priority = [.active] + AppCondition.allCases.filter { $0 != .active }
        #expect(scene(icon)?.points.first == .filled(color: AppCondition.active.color))
        #expect(AggregationMetric.battery.reading(.placeholder).percent == 100)
        let missing = StatusSnapshot(battery: .absent, wifi: .placeholder, volume: .placeholder)
        #expect(AggregationMetric.battery.reading(missing).state == .unknown)
    }
}
