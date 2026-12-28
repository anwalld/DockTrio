import Foundation

struct AppStatusPanelModule: Codable, Equatable, Identifiable, Sendable {
    enum DeviceFilter: String, Codable, CaseIterable, Sendable {
        case all, audio, mouse, keyboard

        func includes(_ kind: BluetoothDeviceKind) -> Bool {
            switch self {
            case .all: true
            case .audio: kind == .audio
            case .mouse: kind == .peripheral(.mouse)
            case .keyboard: kind == .peripheral(.keyboard)
            }
        }
    }

    let id: String
    let kind: String
    var hidden = false
    var title = ""
    var devices: DeviceFilter = .all
    var hidesPower = false

    init(_ kind: String, id: String = UUID().uuidString) {
        self.id = id
        self.kind = kind
    }

    var section: PopupSection? { PopupSection(rawValue: kind) }
}

struct AppStatusPanelOptions: Codable, Equatable, Sendable {
    enum Display: String, Codable, CaseIterable, Sendable, Identifiable {
        case icons, list, details
        var id: Self { self }
    }
    enum Action: String, Codable, Sendable {
        case panel, application, settings, none
        case battery, wifi, inputSource, cpu
        case mute, refresh

        var detailSection: PopupSection? {
            switch self {
            case .battery: .battery
            case .wifi: .network
            case .inputSource: .inputSource
            case .cpu: .hardwareMonitor
            default: nil
            }
        }
    }

    var modules: [AppStatusPanelModule] = []
    var display: Display = .details
    var action: Action = .panel
    var applicationID: String?
    var background: String?
    var animation: String?
    var width: Int = 330
    var bold: Bool?
    var thickSliders: Bool?
    var hover: Bool?

    var isValid: Bool {
        (330...480).contains(width) && Set(modules.map(\.id)).count == modules.count
            && modules.allSatisfy { !$0.id.isEmpty && ($0.section != nil || ["divider", "title"].contains($0.kind)) }
            && (background == nil || material != nil) && (animation == nil || transition != nil)
    }

    var panelWidth: CGFloat { CGFloat(min(max(width, 330), 480)) }
    var visibleModules: [AppStatusPanelModule] { modules.filter { !$0.hidden } }
    var sections: [PopupSection] { visibleModules.compactMap(\.section) }
    var material: PanelBackgroundStyle? { background.flatMap(PanelBackgroundStyle.init(rawValue:)) }
    var transition: PanelOpenAnimation? { animation.flatMap(PanelOpenAnimation.init(rawValue:)) }

    mutating func restoreAppearance() {
        width = 330
        background = nil
        animation = nil
        bold = nil
        thickSliders = nil
        hover = nil
    }

    @discardableResult
    mutating func move(_ source: String, to target: String) -> Bool {
        guard source != target,
              let from = modules.firstIndex(where: { $0.id == source }),
              let to = modules.firstIndex(where: { $0.id == target }) else { return false }
        let value = modules.remove(at: from)
        modules.insert(value, at: to)
        return true
    }
}

extension AppStatusIcon {
    var resolvedPanel: AppStatusPanelOptions {
        if let panelOptions { return panelOptions }
        return AppStatusPanelOptions(modules: panelSections.enumerated().map { index, kind in
            AppStatusPanelModule(kind, id: "\(id.uuidString)-\(index)")
        })
    }

    mutating func updatePanel(_ change: (inout AppStatusPanelOptions) -> Void) {
        var next = resolvedPanel
        change(&next)
        panelOptions = next
        panelSections = next.sections.map(\.rawValue)
    }
}
