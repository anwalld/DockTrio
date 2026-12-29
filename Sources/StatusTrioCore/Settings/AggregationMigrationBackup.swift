import Foundation

/// Local, pre-load snapshot only. In particular, loading menu-bar instances can
/// reconcile and rewrite both v1 and v3. Preserve the exact original bytes and
/// absent keys, not a normalized export of the post-migration store.
@MainActor
enum AggregationMigrationBackup {
    static let key = "aggregation.preUpgrade.011"
    private static let keys = [
        AppStatusConfiguration.key, MenuBarInstancesPersistence.legacyDefaultsKey,
        MenuBarInstancesPersistence.fullDefaultsKey, MenuBarGroupsPersistence.defaultsKey,
        SettingsStore.hardwareRingConfigurationDefaultsKey, SettingsStore.appIconPlacementDefaultsKey,
        SettingsStore.showsDockIconDefaultsKey, SettingsStore.showsMenuBarIconsDefaultsKey,
        SettingsStore.showsMenuBarTextInstancesDefaultsKey, SettingsStore.iconSizeDefaultsKey,
        SettingsStore.ringShapeDefaultsKey, SettingsStore.ringStrokeStyleDefaultsKey,
        SettingsStore.connectionCenterSourceDefaultsKey, SettingsStore.bottomIndicatorSourceDefaultsKey,
        SettingsStore.popupSectionOrderDefaultsKey, SettingsStore.enabledPopupSectionsDefaultsKey
    ]

    static func captureOnce(in defaults: UserDefaults) {
        guard defaults.object(forKey: key) == nil else { return }
        var original = [String: Any]()
        for field in keys { original[field] = defaults.object(forKey: field) }
        guard !original.isEmpty else { return }
        defaults.set(original, forKey: key)
    }

    /// Invoke with the store stopped, before launching the previous version.
    @discardableResult
    static func restoreBeforeLaunch(in defaults: UserDefaults) -> Bool {
        guard let original = defaults.dictionary(forKey: key), !original.isEmpty,
              Set(original.keys).isSubset(of: keys) else { return false }
        for field in keys {
            if let value = original[field] { defaults.set(value, forKey: field) }
            else { defaults.removeObject(forKey: field) }
        }
        return true
    }
}
