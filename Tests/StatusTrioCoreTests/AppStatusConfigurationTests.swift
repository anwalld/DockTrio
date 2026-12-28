import Foundation
import Testing
@testable import StatusTrioCore

struct AppStatusConfigurationTests {
    @Test func flatGroupsAndConfirmedMigration() throws {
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
        let before = config
        let candidate = AppStatusMember(id: first.id, team: first.team, position: 0)
        config.bind(candidate, to: destination)
        #expect(config == before)
        config.bind(candidate, to: destination, confirmed: true)
        #expect(config.owner(of: first.id)?.id == destination)
        #expect(config.icons[1].members.last?.colors["active"] == userColor)
        #expect(config.icons[1].members.last?.signals == [.messages])
        config.remove(app: "chat.two", confirmed: false)
        #expect(config.icons.count == 2)
        config.remove(app: "chat.two", confirmed: true)
        config.bind(.init(id: "next", team: nil, position: 0), to: nil)
        #expect(config.icons.map(\.number) == [2, 3])
        #expect(AppStatusConfiguration.decode(try JSONEncoder().encode(config)) == config)
        var invalid = config
        invalid.icons[0].members = []
        #expect(!invalid.isValid)
        invalid = config
        invalid.icons[0].members.append(first)
        #expect(!invalid.isValid)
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
