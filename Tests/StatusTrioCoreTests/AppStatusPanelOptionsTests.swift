import Foundation
import Testing
@testable import StatusTrioCore

struct AppStatusPanelOptionsTests {
    @Test func independentBluetoothModulesSurviveRoundTrip() throws {
        var icon = AppStatusIcon(id: UUID(), number: 1, pointCount: 0, members: [])
        icon.panelSections = ["bluetooth", "volume"]
        let original = icon
        let audio = icon.resolvedPanel.modules[0].id
        let mouse = AppStatusPanelModule("bluetooth")
        icon.updatePanel {
            $0.modules[0].devices = .audio
            $0.modules[0].hidesPower = true
            $0.modules.append(mouse)
            $0.modules[2].devices = .mouse
            $0.move(mouse.id, to: audio)
        }
        let config = AppStatusConfiguration(icons: [icon], nextNumber: 2)
        let restored = try #require(AppStatusConfiguration.decode(JSONEncoder().encode(config)))
        let saved = restored.icons[0].resolvedPanel
        #expect(saved.sections == [.bluetooth, .bluetooth, .volume])
        #expect(saved.modules[0].devices.includes(.peripheral(.mouse)))
        #expect(!saved.modules[0].devices.includes(.audio))
        #expect(saved.modules[1].devices.includes(.audio))
        #expect(!saved.modules[1].devices.includes(.unknown))
        #expect(saved.modules.map(\.hidesPower) == [false, true, false])
        #expect(original.resolvedPanel.modules[0].devices == .all)
        #expect(original.panelOptions == nil)
    }

    @Test func appearanceResetKeepsModulesActionAndAppDisplay() {
        var options = AppStatusPanelOptions()
        options.modules = [.init("title"), .init("divider"), .init("volume"), .init("hardwareMonitor")]
        options.modules[2].hidden = true
        options.width = 400
        options.action = .application
        options.applicationID = "example.app"
        options.display = .icons
        options.hover = false
        options.background = "solid"
        options.animation = "none"
        options.restoreAppearance()
        #expect(options.panelWidth == 330)
        #expect(options.material == nil && options.transition == nil && options.hover == nil)
        #expect(options.display == .icons && options.action == .application)
        #expect(options.applicationID == "example.app")
        #expect(options.visibleModules.map(\.kind) == ["title", "divider", "hardwareMonitor"])
        #expect(options.sections == [.hardwareMonitor])
        #expect(options.modules.count == 4)
        #expect(options.isValid)
        options.modules.append(options.modules[0])
        #expect(!options.isValid)
    }
}

extension AppStatusPanelOptionsTests {
    @MainActor @Test func sectionDemandIsScopedToTheOpenPanel() {
        let fixture = PanelStoreFixture()
        let panel = fixture.makePanel()
        defer { panel.stop(); fixture.store.stop() }
        let shared = fixture.settings.visiblePopupSections
        panel.startAggregate(sections: [.volume, .volume, .inputSource])
        #expect(panel.visiblePopupSections == [.volume, .inputSource])
        panel.showInputSourcePage()
        #expect(panel.route == .inputSource)
        panel.startAggregate(sections: [.network])
        #expect(panel.route == .summary)
        #expect(panel.visiblePopupSections == [.network])
        panel.showInputSourcePage()
        #expect(panel.route == .summary)
        panel.stop()
        panel.start()
        #expect(panel.visiblePopupSections == shared)
        #expect(fixture.settings.visiblePopupSections == shared)
    }
}
