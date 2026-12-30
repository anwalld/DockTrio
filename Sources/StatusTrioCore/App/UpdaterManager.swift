import AppKit
import Combine
import Sparkle
import SwiftUI

@MainActor
final class UpdaterManager: NSObject, ObservableObject, SPUUpdaterDelegate {
    static let shared = UpdaterManager()

    @Published var updateChannel = UpdateChannel.load(from: .standard) {
        didSet {
            if updateChannel != oldValue { updateChannel.save(to: .standard) }
        }
    }
    @Published private(set) var isReturningToStable = false
    private var returnTask: Task<Void, Never>?
    private var sparkleExtractedUpdate = false
    @Published private(set) var sessionInProgress = false
    @Published private(set) var canCheckForUpdates = false
    @Published private(set) var automaticallyChecksForUpdates = false

    private lazy var userDriver: UpdateFallbackUserDriver = {
        let driver = UpdateFallbackUserDriver(hostBundle: .main, delegate: nil)
        driver.shouldSuppressUpdaterError = { [weak self] error in
            self?.updateCycle.canSuppressErrorForRetry(error) == true
        }
        return driver
    }()
    private lazy var updater = SPUUpdater(
        hostBundle: .main,
        applicationBundle: .main,
        userDriver: userDriver,
        delegate: self
    )
    private var updateCycle = UpdateCycleState(directOnly: AppMetadata.isDockTrio)
    private var manualUpdatePresentation: ManualUpdatePresentation?

    /// Injectable full-screen probe. Tests replace it to exercise the gate
    /// without a real full-screen Space.
    var isFullScreenActive: @MainActor () -> Bool = { FullScreenActivity.isActive() }
    private var fullScreenMonitor: FullScreenActivityMonitor?
    /// Set when a scheduled check is postponed because another app owns the
    /// screen; cleared when the postponed check is finally run.
    private var didPostponeScheduledCheckForFullScreen = false

    var automaticallyChecksForUpdatesBinding: Binding<Bool> {
        Binding(
            get: { self.automaticallyChecksForUpdates },
            set: { self.updater.automaticallyChecksForUpdates = $0 }
        )
    }

    private override init() {
        super.init()

        updater.publisher(for: \.sessionInProgress)
            .assign(to: &$sessionInProgress)
        updater.publisher(for: \.canCheckForUpdates)
            .assign(to: &$canCheckForUpdates)
        updater.publisher(for: \.automaticallyChecksForUpdates)
            .assign(to: &$automaticallyChecksForUpdates)
    }

    func start(activationPolicy: AppActivationPolicy) {
        manualUpdatePresentation = ManualUpdatePresentation(
            activationPolicy: activationPolicy
        )
        guard AppMetadata.isDockTrio, AppMetadata.developmentCodename == nil,
              directFeedURLString() == AppMetadata.updateFeed else { return }
        #if DEBUG
        return
        #else
        do {
            try updater.start()
        } catch {
            NSAlert(error: error).applyingStatusTrioAppearance(.persisted())
                .runModal()
        }
        startFullScreenMonitor()
        #endif
    }

    func checkForUpdates(preference: UpdatePreference = .githubFirst) {
        guard AppMetadata.isDockTrio, AppMetadata.developmentCodename == nil,
              directFeedURLString() == AppMetadata.updateFeed else { return }
        #if DEBUG
        return
        #else
        guard canCheckForUpdates, !isReturningToStable else { return }
        if sessionInProgress {
            // Sparkle can bring an existing update window back to the front.
            updater.checkForUpdates()
            return
        }

        manualUpdatePresentation?.begin()
        guard let channel = chooseUpdateChannel(), canCheckForUpdates, !sessionInProgress,
              updateCycle.beginManual(preference: preference) else {
            manualUpdatePresentation?.end()
            return
        }
        if updateChannel != channel { updateChannel = channel }
        updater.checkForUpdates()
        #endif
    }

    private func chooseUpdateChannel() -> UpdateChannel? {
        let localization = Localization()
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = localization.string(.settingsUpdatesChannel)
        alert.informativeText = localization.string(.settingsUpdatesChannelDescription)
        let picker = NSPopUpButton(frame: .zero, pullsDown: false)
        picker.setAccessibilityLabel(alert.messageText)
        let channels = UpdateChannel.allCases
        for channel in channels {
            picker.addItem(withTitle: localization.string(channel.titleKey))
            if channel == updateChannel { picker.selectItem(at: picker.numberOfItems - 1) }
        }
        picker.sizeToFit()
        alert.accessoryView = picker
        alert.addButton(withTitle: localization.string(.settingsUpdatesCheck))
        alert.addButton(withTitle: localization.string(.commonCancel))
        guard alert.applyingStatusTrioAppearance(.persisted()).runModal() == .alertFirstButtonReturn,
              channels.indices.contains(picker.indexOfSelectedItem) else { return nil }
        return channels[picker.indexOfSelectedItem]
    }

    /// Defers only background (scheduled) checks while another app owns the
    /// screen; a check the user asked for must still run.
    ///
    /// Throwing aborts the check before Sparkle fetches the appcast or shows
    /// any alert. Sparkle suppresses updater errors that happen before an
    /// update was presented, so the deferral is silent. The postponed check is
    /// re-run when the full-screen session ends.
    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        guard !isReturningToStable else { throw CancellationError() }
        guard shouldDeferUpdateCheck(updateCheck) else {
            if updateCheck == .updatesInBackground {
                didPostponeScheduledCheckForFullScreen = false
            }
            return
        }
        didPostponeScheduledCheckForFullScreen = true
        throw Self.fullScreenPostponementError()
    }

    /// Pure decision shared by the delegate and tests.
    func shouldDeferUpdateCheck(_ updateCheck: SPUUpdateCheck) -> Bool {
        updateCheck == .updatesInBackground && isFullScreenActive()
    }

    private func startFullScreenMonitor() {
        let monitor = FullScreenActivityMonitor(
            probe: { [weak self] in self?.isFullScreenActive() ?? false }
        )
        monitor.onExitFullScreen = { [weak self] in
            self?.resumePostponedScheduledCheck()
        }
        monitor.start()
        fullScreenMonitor = monitor
    }

    private func resumePostponedScheduledCheck() {
        guard didPostponeScheduledCheckForFullScreen else { return }
        guard !isFullScreenActive() else { return }
        didPostponeScheduledCheckForFullScreen = false
        guard automaticallyChecksForUpdates, canCheckForUpdates else { return }
        updater.checkForUpdatesInBackground()
    }

    private static func fullScreenPostponementError() -> NSError {
        NSError(
            domain: "com.lingsmbp.StatusTrio.Updater",
            code: 1,
            userInfo: [
                NSLocalizedDescriptionKey:
                    "Update check postponed while another app is in full screen.",
            ]
        )
    }

    /// Raw appcast URL from Info.plist, before mirroring. Injectable for tests.
    var directFeedURLString: () -> String? = {
        Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String
    }

    func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        updateChannel.allowedChannels
    }

    func feedURLString(for updater: SPUUpdater) -> String? {
        if !updateCycle.isActive {
            _ = updateCycle.beginAutomaticIfIdle()
        }
        return currentProxiedFeedURLString()
    }

    func currentProxiedFeedURLString() -> String? {
        guard let directURLString = directFeedURLString() else { return nil }
        return updateCycle.appcastURLString(from: updateChannel.feedURLString(from: directURLString))
    }

    @discardableResult
    func advanceUpdateSource(after error: Error?) -> Bool {
        let advanced = updateCycle.advanceForTest(error)
        if !advanced { updateCycle.resetForTest() }
        return advanced
    }

    func restoreInitialUpdateSource() {
        updateCycle.resetForTest()
    }

    func updater(
        _ updater: SPUUpdater,
        willDownloadUpdate item: SUAppcastItem,
        with request: NSMutableURLRequest
    ) {
        guard let fileURL = item.fileURL else { return }
        updateCycle.markDownloading()
        request.url = updateCycle.downloadURL(for: fileURL)
    }

    func updater(
        _ updater: SPUUpdater,
        didFinishUpdateCycleFor updateCheck: SPUUpdateCheck,
        error: Error?
    ) {
        updateCycle.prepareForRetryAfterFinishedCycle()
        if updateCycle.advanceAfterError(error) {
            retryUpdateCheck(updateCheck)
            return
        }

        let giteeMayLag = updateCycle.isGiteeFirstCycle && Self.isNoUpdateError(error)
        updateCycle.finish()
        manualUpdatePresentation?.end()
        if giteeMayLag {
            presentGiteeMirrorMayLagAlert()
        }
    }

    private static func isNoUpdateError(_ error: Error?) -> Bool {
        guard let nsError = error as NSError? else { return false }
        if nsError.domain == SUSparkleErrorDomain,
           nsError.code == Int(SUError.noUpdateError.rawValue) {
            return true
        }
        guard let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error else { return false }
        return isNoUpdateError(underlying)
    }

    private func presentGiteeMirrorMayLagAlert() {
        let localization = Localization()
        let alert = NSAlert()
        alert.messageText = localization.string(.settingsUpdatesGiteeLaggingTitle)
        alert.informativeText = localization.string(.settingsUpdatesGiteeLaggingMessage)
        alert.alertStyle = .informational
        alert.addButton(withTitle: "OK")
        alert.applyingStatusTrioAppearance(.persisted()).runModal()
    }

    func updater(_ updater: SPUUpdater, didExtractUpdate item: SUAppcastItem) {
        // Sparkle may schedule installation on quit even after its session ends.
        sparkleExtractedUpdate = true
    }

    func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) {
        updateCycle.markInstalling()
    }

    private func retryUpdateCheck(_ updateCheck: SPUUpdateCheck) {
        switch updateCheck {
        case .updates:
            updater.checkForUpdates()
        case .updatesInBackground:
            updater.checkForUpdatesInBackground()
        default:
            break
        }
    }
}

extension UpdaterManager {
    var isPreviewBuild: Bool {
        AppMetadata.isDockTrio && AppMetadata.developmentCodename == nil
            && Bundle.main.object(forInfoDictionaryKey: "STUpdateChannel") as? String == UpdateChannel.preview.rawValue
            && directFeedURLString() == AppMetadata.updateFeed
    }

    func cancelReturnToStable() {
        returnTask?.cancel()
    }

    func returnToStable() {
        guard isPreviewBuild, canCheckForUpdates, !sessionInProgress, !isReturningToStable else { return }
        isReturningToStable = true
        returnTask = Task {
            defer {
                isReturningToStable = false
                returnTask = nil
            }
            let localization = Localization()
            do {
                guard !sparkleExtractedUpdate,
                      let raw = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
                      let current = Int(raw),
                      let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String
                else { throw StableRelease.Failure.installationFailed }

                let release = try await StableRelease.latest()
                try Task.checkCancellation()
                guard release.build != current, !sessionInProgress else { throw StableRelease.Failure.invalidFeed }
                let downgrade = release.build < current
                guard confirmReturn(to: release, downgrade: downgrade, localization: localization) else { return }
                if !downgrade {
                    // A newer stable build is an ordinary Sparkle upgrade.
                    guard canCheckForUpdates, !sessionInProgress,
                          updateCycle.beginManual(preference: .githubFirst) else { throw StableRelease.Failure.installationFailed }
                    updateChannel = .stable
                    isReturningToStable = false
                    manualUpdatePresentation?.begin()
                    updater.checkForUpdates()
                    return
                }

                let staged = try await release.stage(publicKey: key)
                do {
                    try Task.checkCancellation()
                    guard isPreviewBuild, !sessionInProgress, !sparkleExtractedUpdate else {
                        throw StableRelease.Failure.installationFailed
                    }
                    try release.install(staged, replacing: Bundle.main.bundleURL, currentBuild: current)
                } catch {
                    try? FileManager.default.removeItem(at: staged.deletingLastPathComponent())
                    throw error
                }
                updateChannel = .stable
                NSApplication.shared.terminate(nil)
            } catch {
                guard !Task.isCancelled else { return }
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = aggregationText(localization, "未退回正式版", "Could not return to stable")
                alert.informativeText = aggregationText(
                    localization,
                    "当前应用和更新渠道未更改。请完成待安装的更新，检查网络与应用目录的写入权限后重试。",
                    "Your app and update channel are unchanged. Finish any pending updates, check your connection and app folder permissions, then try again."
                )
                alert.applyingStatusTrioAppearance(.persisted()).runModal()
            }
        }
    }

    private func confirmReturn(to release: StableRelease, downgrade: Bool, localization: Localization) -> Bool {
        let version = "\(release.version) (\(release.build))"
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = aggregationText(localization, "退回正式版 \(version)？", "Return to stable \(version)?")
        let action = downgrade ? aggregationText(
            localization,
            "将替换当前应用并退出，请重新打开 DockTrio。先行版应用副本会保留在 ~/Library/Application Support/DockTrio/Backups。此副本不包含设置。",
            "DockTrio will be replaced and quit. Open it again to use the stable version. A copy of the preview app, without settings, will remain in ~/Library/Application Support/DockTrio/Backups."
        ) : aggregationText(localization, "将切换到正式渠道并打开更新安装窗口。", "This switches to the stable channel and opens the update installer.")
        alert.informativeText = aggregationText(
            localization,
            "先行版独有的功能将不可用，正式版无法识别的配置可能丢失。建议先取消并导出设置。",
            "Preview-only features will be unavailable. Settings the stable version cannot read may be lost. Consider cancelling and exporting your settings first."
        ) + "\n\n" + action
        alert.addButton(withTitle: localization.string(.commonCancel))
        alert.addButton(withTitle: aggregationText(localization, "退回正式版", "Return to Stable")).hasDestructiveAction = true
        return alert.applyingStatusTrioAppearance(.persisted()).runModal() == .alertSecondButtonReturn
    }
}
