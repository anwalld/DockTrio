import AppKit
import Combine
import SwiftUI

struct GeneralSectionView: View {
    @Environment(\.openSettingsSection) private var openSettingsSection
    @ObservedObject var store: SettingsStore
    @ObservedObject var localization: Localization
    var globalShortcutController: GlobalShortcutController? = nil
    /// Used only to report which quick actions are available right now. Optional
    /// so previews/tests can render the pane without the full app graph.
    var statusStore: SystemStatusStore? = nil
    var chargeToFullNow: ChargeToFullNowController? = nil
    /// The Settings root supplies its stable session. Standalone panes own a local fallback.
    @StateObject private var transferSession: SettingsTransferSession
    /// Window-size reset, supplied by the Settings window.
    var onResetWindowSize: () -> Void = {}

    init(
        store: SettingsStore,
        localization: Localization,
        globalShortcutController: GlobalShortcutController? = nil,
        statusStore: SystemStatusStore? = nil,
        chargeToFullNow: ChargeToFullNowController? = nil,
        transferSession: SettingsTransferSession? = nil,
        onResetWindowSize: @escaping () -> Void = {}
    ) {
        self.store = store
        self.localization = localization
        self.globalShortcutController = globalShortcutController
        self.statusStore = statusStore
        self.chargeToFullNow = chargeToFullNow
        self.onResetWindowSize = onResetWindowSize
        _transferSession = StateObject(wrappedValue: transferSession ?? SettingsTransferSession(
            store: store, localization: localization
        ))
    }

    @ObservedObject private var launchAtLogin: LaunchAtLoginManager = .shared
    @ObservedObject private var updaterManager: UpdaterManager = .shared
    @ObservedObject private var helper: PrivilegedHelperManager = .shared
    /// Quick-action availability only. The page used to inherit these updates
    /// from the Settings root's whole-store observation; now it subscribes to
    /// exactly the two values the picker reads.
    @State private var canMuteSlice: Bool?
    @State private var wifiAvailableSlice: Bool?

    var body: some View {
        SettingsPage {
            directory
            defaultAppearance
            sourceUsage
            systemGroup
            windowResetGroup
            quickActionsGroup
            SettingsTransferView(
                session: transferSession,
                localization: localization
            )
            .id("general.group.transfer")
            if !AppMetadata.isDockTrio { analyticsGroup }
            if updaterManager.canCheckForUpdates || updaterManager.isReturningToStable {
                updatesGroup
            }
        }
        .onAppear {
            launchAtLogin.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // The login item is managed in System Settings; re-read on return
            // so the toggle and a stale failure row follow the system.
            launchAtLogin.refresh()
        }
        .onReceive(canMutePublisher) { canMuteSlice = $0 }
        .onReceive(wifiAvailablePublisher) { wifiAvailableSlice = $0 }
    }

    private var canMute: Bool {
        canMuteSlice ?? statusStore?.liveVolume.canMute ?? false
    }

    private var wifiAvailable: Bool {
        wifiAvailableSlice ?? ((statusStore?.snapshot.wifi.state ?? .unavailable) != .unavailable)
    }

    private var canMutePublisher: AnyPublisher<Bool, Never> {
        guard let statusStore else { return Empty().eraseToAnyPublisher() }
        return statusStore.$liveVolume.map(\.canMute).removeDuplicates().eraseToAnyPublisher()
    }

    private var wifiAvailablePublisher: AnyPublisher<Bool, Never> {
        guard let statusStore else { return Empty().eraseToAnyPublisher() }
        return statusStore.$snapshot
            .map { $0.wifi.state != .unavailable }
            .removeDuplicates()
            .eraseToAnyPublisher()
    }

    private var directory: some View {
        SettingsGroup(revealID: "general.group.directory") {
            ForEach(SettingsSidebarGroup.allCases) { group in
                if group != .iconAndMenuBar { SettingsDivider() }
                SettingsRow(
                    title: group.title(localization),
                    leading: { SettingsIcon(glyph: group.glyph, tint: group.tint, size: SettingsSidebarMetrics.tileSize) },
                    trailing: {
                        Menu(aggregationText(localization, "前往设置", "Go to Settings")) {
                            ForEach(group.directorySections) { section in
                                Button(section.title(localization)) { openSettingsSection(section) }
                            }
                        }
                        .frame(width: SettingsMetrics.menuPickerWidth)
                    }
                )
            }
        }
    }

    private var sourceUsage: some View {
        let config = store.appStatusGroups
        let visible = config.icons.filter { config.isDisplayed($0, dock: store.showsDockIcon) }
        return DisclosureGroup(aggregationText(localization, "聚合图标的数据来源", "Aggregate icon sources")) {
            ForEach(AggregationMetric.allCases, id: \.self) { metric in
                let title = localization.string(metric == .charging ? .settingsMiddleIconChargingStatus : metric.section.titleKey)
                let count = visible.filter { $0.metricDemand.contains(metric) }.count
                SettingsRow(title: title) {
                    Text(String(count)).monospacedDigit()
                }
            }
        }
    }

    private var defaultAppearance: some View {
        SettingsGroup(
            aggregationText(localization, "默认外观", "Default appearance"),
            revealID: "general.group.appearance"
        ) {
            SettingsRow(
                "menubar.rectangle", tint: .indigo,
                title: localization.string(.settingsIconSize),
                subtitle: aggregationText(
                    localization,
                    "应用于主图标和跟随默认大小的图标，保留单独设置的大小。",
                    "Applies to the main icon and icons using the default size. Custom sizes stay unchanged."
                )
            ) {
                HStack(spacing: 8) {
                    Slider(
                        value: Binding(get: { store.iconSize }, set: { store.iconSize = $0.rounded() }),
                        in: SettingsStore.iconSizeRange, step: 1
                    )
                    .controlSize(.small)
                    .accessibilityLabel(localization.string(.settingsIconSize))
                    .accessibilityValue(localization.format(.settingsIconSizeAccessibilityValue, Int(store.iconSize)))
                    Text("\(Int(store.iconSize)) pt")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .frame(width: SettingsMetrics.menuPickerWidth)
            }
        }
    }

    private var systemGroup: some View {
        // The pane is already "General", so the first card carries no repeated
        // section title.
        SettingsGroup(revealID: "general.group.system") {
            // Language
            SettingsRow(
                title: localization.string(.settingsLanguage),
                subtitle: localization.string(.settingsLanguageDescription),
                leading: { SettingsIcon(symbol: "globe", tint: .blue) },
                trailing: {
                    Picker(
                        localization.string(.settingsLanguage),
                        selection: Binding(
                            get: { localization.preference },
                            set: { localization.setPreference($0) }
                        )
                    ) {
                        Text(localization.string(.settingsLanguageFollowSystem))
                            .tag(LanguagePreference.system)

                        ForEach(AppLanguage.allCases) { lang in
                            Text(lang.nativeName)
                                .tag(LanguagePreference.language(lang))
                        }
                    }
                    .labelsHidden()
                    .settingsMenuPickerWidth()
                }
            )

            SettingsDivider()

            // Launch at Login
            VStack(alignment: .leading, spacing: 6) {
                SettingsToggleRow(
                    symbol: "power",
                    tint: .cyan,
                    title: localization.string(.settingsLaunchAtLogin),
                    subtitle: localization.string(.settingsLaunchAtLoginDescription),
                    isOn: launchAtLogin.isEnabledBinding
                )
                .disabled(!launchAtLogin.isAvailable)

                if launchAtLogin.status == .requiresApproval {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(localization.string(.settingsLaunchAtLoginRequiresApproval))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button(localization.string(.settingsLaunchAtLoginOpenLoginItems)) {
                            launchAtLogin.openLoginItemsSettings()
                        }
                        .controlSize(.small)
                    }
                    .padding(.horizontal, SettingsMetrics.rowPaddingH)
                    .padding(.bottom, 6)
                }

                if launchAtLogin.didFailLastOperation {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "exclamationmark.octagon.fill")
                            .foregroundStyle(.red)
                        Text(localization.string(.settingsLaunchAtLoginFailure))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, SettingsMetrics.rowPaddingH)
                    .padding(.bottom, 6)
                }
            }

        }
    }

    /// Snap the Settings window back to its default size so the responsive
    /// layouts can be re-checked at a known width.
    private var windowResetGroup: some View {
        SettingsGroup(localization.string(.menuWindow), revealID: "general.group.window") {
            SettingsRow(
                "macwindow",
                title: localization.string(.settingsResetWindowSize)
            ) {
                Button(localization.string(.settingsHardwareRingReset)) {
                    onResetWindowSize()
                }
                .controlSize(.small)
            }
        }
    }

    private var quickActionsGroup: some View {
        SettingsGroup(
            localization.string(.settingsQuickActionsTitle),
            revealID: "general.group.quickActions"
        ) {
            if let globalShortcutController {
                ShortcutSettingsRow(
                    store: store,
                    controller: globalShortcutController,
                    localization: localization
                )

                SettingsDivider()
            }

            rightClickActionRow
        }
    }

    private var rightClickActionAvailability: MenuBarQuickActionAvailability {
        MenuBarQuickActionAvailability(
            lowPowerMode: store.controlsLowPowerMode && helper.isReady,
            chargeToFullNow: chargeToFullNow?.isSettingAvailable ?? false,
            mute: canMute,
            wifi: wifiAvailable
        )
    }

    /// Single-select right-click action (#209). The selected action's glyph is
    /// the row's tile; an unavailable selection shows a hint that a right-click
    /// will fall back to the menu rather than doing nothing.
    private var rightClickActionRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            SettingsRow(
                store.menuBarRightClickAction.settingsSymbol,
                tint: .blue,
                title: localization.string(.menuBarRightClickAction),
                subtitle: localization.string(.menuBarRightClickActionDescription)
            ) {
                Picker(
                    localization.string(.menuBarRightClickAction),
                    selection: $store.menuBarRightClickAction
                ) {
                    ForEach(MenuBarRightClickAction.allCases) { action in
                        Text(localization.string(action.titleKey)).tag(action)
                    }
                }
                .labelsHidden()
                .settingsMenuPickerWidth()
            }

            if !rightClickActionAvailability.isAvailable(store.menuBarRightClickAction) {
                SettingsHintRow(text: localization.string(.menuBarRightClickUnavailableHint))
            }
        }
    }

    private var updatesGroup: some View {
        SettingsGroup(
            localization.string(.settingsUpdatesTitle),
            revealID: "general.group.updates"
        ) {
            SettingsToggleRow(
                symbol: "arrow.triangle.2.circlepath",
                tint: .green,
                title: localization.string(.settingsUpdatesAutomatic),
                isOn: updaterManager.automaticallyChecksForUpdatesBinding
            )
            SettingsDivider()
            SettingsRow(
                "arrow.triangle.branch", tint: .blue,
                title: localization.string(.settingsUpdatesChannel),
                subtitle: localization.string(.settingsUpdatesChannelDescription)
            ) {
                Picker(localization.string(.settingsUpdatesChannel), selection: $updaterManager.updateChannel) {
                    ForEach(UpdateChannel.allCases, id: \.self) { channel in
                        Text(localization.string(channel.titleKey)).tag(channel)
                    }
                }
                .labelsHidden()
                .settingsMenuPickerWidth()
                .disabled(updaterManager.sessionInProgress || updaterManager.isReturningToStable)
            }
            if updaterManager.isPreviewBuild {
                SettingsDivider()
                SettingsRow(
                    "arrow.uturn.backward.circle", tint: .orange,
                    title: aggregationText(localization, "退回正式版", "Return to Stable"),
                    subtitle: aggregationText(
                        localization,
                        "先行版独有的功能将不可用，相关配置可能丢失。建议先导出设置。",
                        "Preview-only features will be unavailable and their settings may be lost. Export your settings first."
                    )
                ) {
                    if updaterManager.isReturningToStable {
                        HStack {
                            ProgressView().controlSize(.small)
                            Button(localization.string(.commonCancel)) { updaterManager.cancelReturnToStable() }
                        }
                    } else {
                        Button(aggregationText(localization, "退回正式版…", "Return to Stable…")) {
                            updaterManager.returnToStable()
                        }
                        .disabled(updaterManager.sessionInProgress)
                    }
                }
            }
        }
    }

    private var analyticsGroup: some View {
        SettingsGroup(
            localization.string(.settingsAnalyticsTitle),
            revealID: "general.group.analytics"
        ) {
            SettingsToggleRow(
                symbol: "chart.bar.xaxis",
                tint: .purple,
                title: localization.string(.onboardingAnalyticsToggle),
                subtitle: localization.string(.settingsAnalyticsDescription),
                isOn: Binding(
                    get: { store.sharesAnonymousAnalytics },
                    set: { store.setSharesAnonymousAnalytics($0) }
                )
            )

            SettingsDivider()

            Link(
                localization.string(.settingsAnalyticsPrivacyDetails),
                destination: URL(string: "https://github.com/lingyired/status-trio/blob/main/docs/privacy-telemetry.md")!
            )
            .font(.system(size: 11))
            .padding(.horizontal, SettingsMetrics.rowPaddingH)
            .padding(.vertical, 9)
        }
    }
}
