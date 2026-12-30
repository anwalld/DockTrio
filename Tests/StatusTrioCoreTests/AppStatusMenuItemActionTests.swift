import ApplicationServices
import Testing
@testable import StatusTrioCore

struct AppStatusMenuItemActionTests {
    typealias Action = AppStatusMenuItemAction

    @Test func onlyPressesUniqueItemOnceAndPrefersPrimaryAction() {
        for actions in [[kAXShowMenuAction, kAXPressAction], [kAXShowMenuAction]] {
            var clicks = [String]()
            let result = Action.press(trusted: { true }, items: { [12] }, actions: { _ in actions },
                                      isCurrent: { true }) { item, name in
                #expect(item == 12)
                clicks.append(name)
                return .success
            }
            #expect(result == .invoked)
            #expect(clicks == [actions.last!])
        }
    }

    @Test func refusesUntrustedAmbiguousStaleAndUnsupportedTargets() {
        var performed = 0
        var scans = 0
        func run(_ items: [Int], trusted: Bool = true, current: Bool = true,
                 actions: [String] = [kAXPressAction]) -> Action.Outcome {
            Action.press(trusted: { trusted }, items: { scans += 1; return items }, actions: { _ in actions },
                         isCurrent: { current }) { _, _ in
                performed += 1
                return .success
            }
        }
        #expect(run([1], trusted: false) == .permissionRequired)
        #expect(scans == 0)
        #expect(run([]) == .unsupported)
        #expect(run([1, 2]) == .ambiguous)
        #expect(run([1], current: false) == .staleTarget)
        #expect(run([1], actions: ["AXCancel"]) == .unsupported)
        #expect(performed == 0)
        #expect(Action.Outcome.permissionRequired.offersOpenApplication)
        #expect(!Action.Outcome.staleTarget.offersOpenApplication)
    }

    @Test func revocationOrUnconfirmedClickDoesNotRetry() {
        var trusted = true
        var performed = 0
        func run(revoke: Bool) -> Action.Outcome {
            Action.press(trusted: { trusted }, items: { [1] }, actions: { _ in
                trusted = !revoke
                return [kAXPressAction, kAXShowMenuAction]
            }, isCurrent: { true }) { _, _ in
                performed += 1
                return .cannotComplete
            }
        }
        #expect(run(revoke: true) == .permissionRequired)
        #expect(performed == 0)
        trusted = true
        #expect(run(revoke: false) == .unconfirmed)
        #expect(performed == 1)
        #expect(!Action.Outcome.unconfirmed.offersOpenApplication)
    }
}
