import AppKit
import Testing
@testable import StatusTrioCore

@MainActor struct DockTrioQuitTests {
    @Test func onlyStandardQuitShortcutMatches() {
        #expect(DockTrioSettingsWindow.matchesQuit("q", modifiers: .command))
        #expect(DockTrioSettingsWindow.matchesQuit("Q", modifiers: [.command, .capsLock]))
        #expect(!DockTrioSettingsWindow.matchesQuit("q", modifiers: []))
        #expect(!DockTrioSettingsWindow.matchesQuit("q", modifiers: [.command, .shift]))
        #expect(!DockTrioSettingsWindow.matchesQuit("w", modifiers: .command))
    }
}
