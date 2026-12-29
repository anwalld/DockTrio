import Foundation

/// Use the settings envelope and its existing size/version guards. Bundle and
/// publisher IDs identify the application being configured, never the device.
@MainActor
enum AggregationTransfer {
    static let singleKey = "singleAppStatusIconV1"

    // Local persistence requires a Bool. Portable documents omit it entirely,
    // and older documents cannot grant folding by supplying their own value.
    static func portable(_ groups: AppStatusConfiguration) -> SettingsTransferValue {
        foldingFields(SettingsPreferenceCatalog.encodeAppGroups(groups), importing: false)
    }

    static func decoded(_ value: SettingsTransferValue) -> AppStatusConfiguration? {
        SettingsPreferenceCatalog.decodeAppGroups(foldingFields(value, importing: true))
    }

    private static func foldingFields(_ value: SettingsTransferValue, importing: Bool) -> SettingsTransferValue {
        guard case .object(var groups) = value, case .array(let icons) = groups["icons"] else { return value }
        groups["icons"] = .array(icons.map { icon in
            guard case .object(var fields) = icon, case .array(let members) = fields["members"] else { return icon }
            fields["members"] = .array(members.map { member in
                guard case .object(var app) = member else { return member }
                app["wantsFolding"] = importing ? .bool(false) : nil
                return .object(app)
            })
            return .object(fields)
        })
        return .object(groups)
    }

    static func duplicate(_ value: SettingsTransferValue, in current: AppStatusConfiguration) throws -> AppStatusIcon {
        guard let imported = decoded(value), imported.icons.count == 1, let source = imported.icons.first else {
            throw SettingsTransferError.malformedFile
        }
        let names = Set(current.icons.map { $0.displayName.lowercased() })
        var name = source.displayName
        var index = 2
        while names.contains(name.lowercased()) {
            let suffix = " (\(index))"
            name = String(source.displayName.prefix(64 - suffix.count)) + suffix
            index += 1
        }
        var result = current
        guard result.createIcon(copying: source, name: name) != nil, result.isValid, let copy = result.icons.last else {
            throw SettingsTransferError.malformedFile
        }
        return copy
    }
}
