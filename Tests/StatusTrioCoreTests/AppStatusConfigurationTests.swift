import Foundation
import Testing
@testable import StatusTrioCore

struct AppStatusConfigurationTests {
    @Test func flatGroupsAndIndependentBindings() throws {
        var config = AppStatusConfiguration()
        let userColor = IconRGBA.white
        let first = AppStatusMember(id: "chat.one", team: "TEAM", position: 2, signals: [.messages],
                                    colors: ["active": userColor])
        config.bind(first, to: nil)
        let group = try #require(config.icons.first)
        config.bind(.init(id: "chat.two", team: nil, position: 2), to: group.id, supported: [.messages])
        #expect(config.icons[0].members[1].signals == [.messages])
        #expect(config.icons[0].members[1].colors.isEmpty)
        config.bind(.init(id: "other", team: nil, position: nil), to: nil)
        #expect(config.icons[1].pointCount == 0)
        let destination = config.icons[1].id
        let candidate = AppStatusMember(id: first.id, team: first.team, position: 0)
        let bound = config.bind(candidate, to: destination)
        #expect(bound)
        #expect(config.icons[0].members.first == first)
        #expect(config.icons[1].members.last == candidate)
        let wrongTeam = !config.bind(.init(id: first.id, team: "OTHER", position: 0), to: nil)
        #expect(wrongTeam)
        #expect(config.icons[0].panelMembers.map(\.id) == [first.id, "chat.two"])
        let duplicate = config.addPanelApp(first, to: group.id)
        #expect(!duplicate)
        config.removePanelApp("chat.two", from: group.id)
        config.removePanelApp(first.id, from: group.id)
        #expect(config.icons[0].panelMembers.isEmpty)
        let added = config.addPanelApp(first, to: group.id)
        #expect(added)
        #expect(config.icons[0].panelMembers == [first])
        config.removePanelApp(first.id, from: group.id)
        #expect(config.icons[0].members.first == first)
        #expect(config.icons[1].members.last == candidate)
        config.remove(app: "chat.two", from: group.id, confirmed: false)
        #expect(config.icons[0].members.count == 2)
        config.remove(app: "chat.two", from: group.id, confirmed: true)
        config.remove(app: first.id, from: group.id, confirmed: true)
        #expect(config.icons[0].members.isEmpty)
        #expect(config.icons[1].members.last == candidate)
        config.bind(.init(id: "next", team: nil, position: 0), to: nil)
        #expect(config.icons.map(\.number) == [1, 2, 3])
        #expect(AppStatusConfiguration.decode(try JSONEncoder().encode(config)) == config)
        var invalid = config
        invalid.icons[1].members.append(candidate)
        #expect(!invalid.isValid)
        invalid = config
        invalid.icons[0].panelAppIDs = [first.id]
        #expect(!invalid.isValid)
    }

    @Test func legacyPanelKeepsExistingShortcutsWhenAddingNewSources() throws {
        let id = UUID()
        let app = AppStatusMember(id: "chat", team: nil, position: 0)
        var config = AppStatusConfiguration(icons: [.init(id: id, number: 1, pointCount: 2, members: [app])], nextNumber: 2)
        #expect(config.icons[0].panelMembers == [app])
        let mail = AppStatusMember(id: "mail", team: nil, position: 1)
        config.bind(mail, to: id)
        #expect(config.icons[0].panelMembers == [app, mail])
        config.remove(app: app.id, from: id, confirmed: true)
        #expect(config.icons[0].panelMembers.map(\.id) == ["chat", "mail"])
        #expect(config.icons[0].members.first?.position == nil)
        config.removePanelApp(app.id, from: id)
        #expect(config.icons[0].members.map(\.id) == ["mail"])
        config.removePanelApp(mail.id, from: id)
        let restored = try #require(AppStatusConfiguration.decode(try JSONEncoder().encode(config)))
        #expect(restored.icons[0].panelAppIDs == [])
        #expect(restored.icons[0].panelMembers.isEmpty)
    }

    @Test func legacyExplicitPanelKeepsOrderAndOmissionsAcrossMoves() throws {
        let id = UUID()
        var hidden = AppStatusMember(id: "hidden", team: "TEAM", position: 2)
        let visible = AppStatusMember(id: "visible", team: nil, position: 0)
        let shortcut = AppStatusMember(id: "shortcut", team: nil, position: nil)
        let icon = AppStatusIcon(id: id, number: 1, pointCount: 2, members: [hidden, visible, shortcut],
                                 panelAppIDs: ["shortcut", "visible"])
        let old = AppStatusConfiguration(icons: [icon], nextNumber: 2)
        var config = try #require(AppStatusConfiguration.decode(try JSONEncoder().encode(old)))
        #expect(config.icons[0].panelMembers == [shortcut, visible])
        config.icons[0].resize(to: 1)
        hidden.position = 1
        config.bind(hidden, to: id, confirmed: true)
        #expect(config.icons[0].members.first == hidden)
        let added = AppStatusMember(id: "new", team: nil, position: 0)
        config.bind(added, to: id)
        #expect(config.icons[0].panelMembers == [shortcut, visible, added])
        let impostor = AppStatusMember(id: hidden.id, team: "OTHER", position: nil)
        let rejected = config.addPanelApp(impostor, to: id)
        #expect(!rejected)
        config.addPanelApp(hidden, to: id)
        #expect(config.icons[0].panelMembers == [shortcut, visible, added, hidden])
        #expect(config.isValid)
    }

    @Test func movingIntoSharedSlotUsesSupportedSignalsAndPreservesColors() throws {
        var config = AppStatusConfiguration()
        config.bind(.init(id: "a", team: nil, position: 0), to: nil)
        let id = try #require(config.icons.first?.id)
        var member = AppStatusMember(id: "b", team: nil, position: 1, signals: [.connection], colors: ["active": .white])
        config.bind(member, to: id)
        member.position = 0
        config.bind(member, to: id, confirmed: true, supported: [.running, .connection])
        #expect(config.icons[0].members.last?.signals == [.running])
        #expect(config.icons[0].members.last?.colors["active"] == .white)
    }

    @Test func arcAndRecovery() throws {
        #expect(AggregateIconGeometry.pointAngles(pointCount: 0).isEmpty)
        #expect(abs(AggregateIconGeometry.pointCenters(pointCount: 1)[0].x - 59.5) < 0.001)
        let angles = AggregateIconGeometry.pointAngles(pointCount: 6)
        #expect(abs((angles[1] - angles[0]) * 180 / .pi - 40.44) < 0.01)
        var icon = AppStatusIcon(id: UUID(), number: 1, pointCount: 6, members: (1...6).map { (slot: Int) in
            .init(id: "test.\(slot)", team: nil, position: slot)
        })
        let original = icon
        icon.resize(to: -1)
        icon.resize(to: 7)
        #expect(icon == original)
        icon.resize(to: 2)
        #expect(icon.members.compactMap(\.position) == [1, 2])
        icon.resize(to: 6)
        #expect(icon == original)
        icon.resize(to: 2)
        icon.members.append(.init(id: "new", team: nil, position: 4))
        icon.resize(to: 6)
        #expect(icon.members[3].position == nil)
        #expect(icon.members.last?.position == 4)

        // Custom icon size defaults to following Trio main icon (`nil`) and validates against `16...36`.
        #expect(icon.resolvedIconSize(defaultSize: 24) == 24)
        icon.iconSize = 30
        #expect(icon.resolvedIconSize(defaultSize: 24) == 30)
        var cfg = AppStatusConfiguration(icons: [icon], nextNumber: 2)
        #expect(cfg.isValid)
        cfg.icons[0].iconSize = 10
        #expect(!cfg.isValid)

        // Helper & CoreServices filtering keeps real apps and excludes nested helpers/system daemons.
        #expect(AppDiscovery.isUserSelectableApplicationBundle(URL(fileURLWithPath: "/Applications/Clash Verge.app")))
        #expect(!AppDiscovery.isUserSelectableApplicationBundle(URL(fileURLWithPath: "/System/Library/CoreServices/AccessibilityUIServer.app")))
        #expect(!AppDiscovery.isUserSelectableApplicationBundle(URL(fileURLWithPath: "/Applications/Antigravity.app/Contents/Frameworks/Antigravity Helper.app")))
    }
}
