import AppKit
import ApplicationServices
import Security

/// One user-initiated request. AX elements never leave the worker or survive the click.
actor AppStatusMenuItemAction {
    enum Outcome: Equatable, Sendable {
        case invoked, notRunning, permissionRequired, ambiguous, unsupported, staleTarget, unconfirmed

        var offersOpenApplication: Bool {
            self == .permissionRequired || self == .ambiguous || self == .unsupported
        }
    }

    func invoke(_ app: DiscoveredApp) -> Outcome {
        guard !Task.isCancelled, app.id != Bundle.main.bundleIdentifier,
              AppDiscovery.isUserSelectableApplicationBundle(app.url) else { return .staleTarget }
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: app.id)
        guard let process = running.first else { return .notRunning }
        guard running.count == 1 else { return .ambiguous }
        let pid = process.processIdentifier
        guard pid > 0, pid != getpid(), !process.isTerminated,
              process.bundleIdentifier == app.id,
              process.bundleURL?.standardizedFileURL.path == app.url.standardizedFileURL.path,
              Self.matchesSigningIdentity(app, pid: pid) else { return .staleTarget }

        return Self.press(trusted: { AXIsProcessTrusted() }, items: { () -> [AXUIElement] in
            let application = AXUIElementCreateApplication(pid)
            guard let extras = Self.attribute(application, kAXExtrasMenuBarAttribute, pid: pid),
                  CFGetTypeID(extras) == AXUIElementGetTypeID() else { return [] }
            let bar = extras as! AXUIElement
            guard Self.attribute(bar, kAXRoleAttribute, pid: pid) as? String == kAXMenuBarRole,
                  let children = Self.attribute(bar, kAXChildrenAttribute, pid: pid) as? [AnyObject],
                  children.allSatisfy({ CFGetTypeID($0) == AXUIElementGetTypeID() }) else { return [] }
            return children.map { $0 as! AXUIElement }
        }, actions: { item in
            guard Self.attribute(item, kAXRoleAttribute, pid: pid) as? String == kAXMenuBarItemRole else { return [] }
            var actions: CFArray?
            guard AXUIElementCopyActionNames(item, &actions) == .success else { return [] }
            return actions as? [String] ?? []
        }, isCurrent: {
            !process.isTerminated &&
                NSRunningApplication.runningApplications(withBundleIdentifier: app.id) == [process] &&
                NSRunningApplication(processIdentifier: pid) == process
        }, perform: { element, action in
            AXUIElementPerformAction(element, action as CFString)
        })
    }

    /// Reject a foreign AX owner before reading further or performing any action.
    private static func attribute(_ element: AXUIElement, _ key: String, pid: pid_t) -> CFTypeRef? {
        var owner: pid_t = 0
        var value: CFTypeRef?
        guard !Task.isCancelled, AXUIElementGetPid(element, &owner) == .success, owner == pid,
              AXUIElementSetMessagingTimeout(element, 0.2) == .success,
              AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }

    private static func matchesSigningIdentity(_ app: DiscoveredApp, pid: pid_t) -> Bool {
        let attributes: [CFString: Any] = [kSecGuestAttributePid: pid]
        var guest: SecCode?
        var code: SecStaticCode?
        var signing: CFDictionary?
        guard SecCodeCopyGuestWithAttributes(nil, attributes as CFDictionary, [], &guest) == errSecSuccess,
              let guest, SecCodeCheckValidity(guest, [], nil) == errSecSuccess,
              SecCodeCopyStaticCode(guest, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &signing) == errSecSuccess,
              let info = signing as? [String: Any] else { return false }
        return info[kSecCodeInfoIdentifier as String] as? String == app.id &&
            info[kSecCodeInfoTeamIdentifier as String] as? String == app.team
    }

    static func press<Element>(trusted: () -> Bool, items: () -> [Element], actions: (Element) -> [String],
                               isCurrent: () -> Bool, perform: (Element, String) -> AXError) -> Outcome {
        guard !Task.isCancelled else { return .staleTarget }
        guard trusted() else { return .permissionRequired }
        let candidates = items()
        guard let item = candidates.first else { return trusted() ? .unsupported : .permissionRequired }
        guard candidates.count == 1 else { return .ambiguous }
        let supported = actions(item)
        guard let action = [kAXPressAction, kAXShowMenuAction].first(where: { supported.contains($0) }) else {
            return trusted() ? .unsupported : .permissionRequired
        }
        guard !Task.isCancelled, isCurrent() else { return .staleTarget }
        guard trusted() else { return .permissionRequired }
        switch perform(item, action) {
        case .success: return .invoked
        case .apiDisabled: return .permissionRequired
        case .actionUnsupported: return .unsupported
        // A tracking menu can outlive the AX timeout. Never send a second click or auto-launch on timeout.
        default: return .unconfirmed
        }
    }
}
