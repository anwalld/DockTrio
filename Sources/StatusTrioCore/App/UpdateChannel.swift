import Foundation

/// A local opt-in. Neither an imported preference nor a stored URL can supply
/// an alternative Sparkle endpoint.
enum UpdateChannel: String, CaseIterable, Sendable {
    case stable
    case preview

    static let defaultsKey = "dockTrioUpdateChannel"

    static func load(from defaults: UserDefaults) -> Self {
        guard let value = defaults.string(forKey: defaultsKey) else { return .stable }
        return Self(rawValue: value) ?? .stable
    }

    func save(to defaults: UserDefaults) {
        defaults.set(rawValue, forKey: Self.defaultsKey)
    }

    var titleKey: LocalizationKey {
        self == .stable ? .settingsUpdatesStable : .settingsUpdatesPreview
    }

    var allowedChannels: Set<String> {
        self == .preview ? [rawValue] : []
    }

    func feedURLString(from bundledFeed: String) -> String {
        guard self == .preview, bundledFeed == AppMetadata.updateFeed else { return bundledFeed }
        return "https://raw.githubusercontent.com/anwalld/DockTrio/preview/appcast.xml"
    }
}
