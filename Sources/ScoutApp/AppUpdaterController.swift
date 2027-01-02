import AppKit
import Foundation
import ScoutCore

@MainActor
final class AppUpdaterController: ObservableObject {
    static let snoozeIntervalSeconds: TimeInterval = 86_400

    enum UpdateState: Equatable {
        case idle
        case checking
        case upToDate(SemanticVersion)
        case available(ReleaseInfo)
        case installing(UpdateInstallStage)
        case failed(String)
    }

    @Published private(set) var state: UpdateState = .idle
    @Published var automaticallyInstallUpdates: Bool {
        didSet {
            guard automaticallyInstallUpdates != oldValue else { return }
            preferences.automaticallyInstallUpdates = automaticallyInstallUpdates
            if automaticallyInstallUpdates {
                maybeScheduleOrStartIdleAutoInstall()
            } else {
                pendingIdleAutoInstall = nil
            }
        }
    }

    @Published private(set) var bannerRelease: ReleaseInfo?
    @Published private(set) var availableRelease: ReleaseInfo?
    @Published private(set) var skippedVersion: String?
    @Published private(set) var lastCheckedAt: Date?

    let currentVersion: SemanticVersion
    let signingInfo: SigningIdentityInfo
    let isBundledApp: Bool

    var onBannerChanged: ((ReleaseInfo?) -> Void)?
    var onUserInitiatedUpdateAvailable: ((ReleaseInfo) -> Void)?

    private let updater: AppUpdater
    private let preferences: any UpdatePreferencesStoring
    private let bundleURL: URL
    private let now: () -> Date
    private let onRequestTerminate: () -> Void
    private var isPanelVisible: () -> Bool = { false }
    private var pendingIdleAutoInstall: ReleaseInfo?
    private var activeTask: Task<Void, Never>?
    private var backgroundCheckTask: Task<Void, Never>?

    init(
        updater: AppUpdater,
        preferences: any UpdatePreferencesStoring,
        currentVersion: SemanticVersion,
        signingInfo: SigningIdentityInfo,
        isBundledApp: Bool,
        bundleURL: URL,
        now: @escaping () -> Date = Date.init,
        onRequestTerminate: @escaping () -> Void = { NSApp.terminate(nil) }
    ) {
        self.updater = updater
        self.preferences = preferences
        self.currentVersion = currentVersion
        self.signingInfo = signingInfo
        self.isBundledApp = isBundledApp
        self.bundleURL = bundleURL
        self.now = now
        self.onRequestTerminate = onRequestTerminate
        self.automaticallyInstallUpdates = preferences.automaticallyInstallUpdates
        self.skippedVersion = preferences.skippedUpdateVersion
        self.lastCheckedAt = preferences.lastUpdateCheckAt
    }

    convenience init(bundle: Bundle = .main, preferences: (any UpdatePreferencesStoring)? = nil) {
        let versionString = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
        let version = SemanticVersion(parsing: versionString) ?? SemanticVersion(major: 0, minor: 1, patch: 0)
        let isBundled = bundle.bundleURL.pathExtension == "app"
        let signing = isBundled ? AppUpdater.inspectBundleSignature(at: bundle.bundleURL) : .unsigned
        self.init(
            updater: AppUpdater(currentVersion: version),
            preferences: preferences ?? ScoutSettings(),
            currentVersion: version,
            signingInfo: signing,
            isBundledApp: isBundled,
            bundleURL: bundle.bundleURL
        )
    }

    var canAutoInstallSilently: Bool {
        isBundledApp && signingInfo.preservesPermissionsAcrossUpdates
    }

    var isInstalling: Bool {
        if case .installing = state {
            return true
        }
        return false
    }

    var canCancelInstall: Bool {
        switch state {
        case .installing(.downloading), .installing(.verifying):
            true
        default:
            false
        }
    }

    var isBusy: Bool {
        switch state {
        case .checking, .installing:
            true
        default:
            false
        }
    }

    var statusText: String {
        switch state {
        case .idle:
            "Not checked yet."
        case .checking:
            "Checking GitHub Releases…"
        case .upToDate(let version):
            "Up to date (v\(version.description))."
        case .available(let release):
            "v\(release.version.description) available"
        case .installing(let stage):
            switch stage {
            case .downloading:
                "Downloading update…"
            case .verifying:
                "Verifying SHA-256 and signature…"
            case .installing:
                "Replacing Scout.app atomically…"
            case .relaunching:
                "Relaunching Scout…"
            }
        case .failed(let message):
            message
        }
    }

    var lastCheckedText: String? {
        guard let lastCheckedAt else { return nil }
        let elapsed = now().timeIntervalSince(lastCheckedAt)
        if elapsed < 60 {
            return "Checked just now"
        }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return "Checked \(formatter.localizedString(for: lastCheckedAt, relativeTo: now()))"
    }

    var checkButtonTitle: String {
        switch state {
        case .checking:
            "Checking…"
        case .installing(.downloading):
            "Downloading…"
        case .installing(.verifying):
            "Verifying…"
        case .installing(.installing):
            "Installing…"
        case .installing(.relaunching):
            "Relaunching…"
        default:
            "Check for Updates"
        }
    }

    var hasPendingIdleAutoInstall: Bool {
        pendingIdleAutoInstall != nil
    }

    func setPanelVisibilityProvider(_ provider: @escaping () -> Bool) {
        self.isPanelVisible = provider
    }

    func startBackgroundChecks(
        isPanelVisible: @escaping () -> Bool,
        initialDelaySeconds: TimeInterval = 15,
        checkIntervalSeconds: TimeInterval = 86_400
    ) {
        self.isPanelVisible = isPanelVisible
        guard !CommandLine.arguments.contains("--smoke-check") else { return }

        backgroundCheckTask?.cancel()
        backgroundCheckTask = Task { [weak self] in
            if initialDelaySeconds > 0 {
                try? await Task.sleep(nanoseconds: UInt64(initialDelaySeconds * 1_000_000_000))
            }
            while !Task.isCancelled {
                guard let self else { return }
                await self.checkForUpdates(userInitiated: false)?.value
                try? await Task.sleep(nanoseconds: UInt64(max(1, checkIntervalSeconds) * 1_000_000_000))
            }
        }
    }

    func stopBackgroundChecks() {
        backgroundCheckTask?.cancel()
        backgroundCheckTask = nil
    }

    @discardableResult
    func checkForUpdates(userInitiated: Bool = true) -> Task<Void, Never>? {
        guard !isBusy else { return nil }
        let previousState = state
        let checkedAt = now()
        lastCheckedAt = checkedAt
        preferences.lastUpdateCheckAt = checkedAt
        state = .checking

        let version = currentVersion
        let updater = self.updater

        activeTask?.cancel()
        let task = Task { [weak self] in
            do {
                let result = try await updater.checkForUpdates(currentVersion: version)
                guard let self, !Task.isCancelled else { return }
                self.applyCheckResult(result, userInitiated: userInitiated)
            } catch is CancellationError {
                guard let self else { return }
                if self.state == .checking {
                    self.state = previousState
                }
            } catch {
                guard let self, !Task.isCancelled else { return }
                if userInitiated {
                    self.state = .failed(error.localizedDescription)
                } else {
                    self.state = previousState
                }
            }
        }
        activeTask = task
        return task
    }

    @discardableResult
    func installAvailableUpdate() -> Task<Void, Never>? {
        guard let release = availableRelease, isBundledApp, !isInstalling else { return nil }
        pendingIdleAutoInstall = nil
        setBannerRelease(nil)
        state = .installing(.downloading)

        let updater = self.updater
        let appURL = self.bundleURL
        let onRequestTerminate = self.onRequestTerminate

        activeTask?.cancel()
        let task = Task { [weak self] in
            do {
                try await updater.downloadAndInstall(
                    release: release,
                    installedAppURL: appURL,
                    onStageChange: { [weak self] stage in
                        self?.state = .installing(stage)
                    },
                    onRequestTerminate: {
                        onRequestTerminate()
                    }
                )
            } catch is CancellationError {
                guard let self else { return }
                self.state = .available(release)
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.state = .failed(error.localizedDescription)
            }
        }
        activeTask = task
        return task
    }

    func cancelInstall() {
        guard isInstalling else { return }
        activeTask?.cancel()
        activeTask = nil
        if let release = availableRelease {
            state = .available(release)
        } else {
            state = .idle
        }
    }

    func deferUpdate() {
        preferences.snoozedUpdateUntil = now().addingTimeInterval(Self.snoozeIntervalSeconds)
        pendingIdleAutoInstall = nil
        setBannerRelease(nil)
    }

    func skipAvailableUpdate() {
        guard let release = availableRelease else { return }
        let versionString = release.version.description
        preferences.skippedUpdateVersion = versionString
        skippedVersion = versionString
        preferences.snoozedUpdateUntil = nil
        pendingIdleAutoInstall = nil
        availableRelease = nil
        state = .idle
        setBannerRelease(nil)
    }

    @discardableResult
    func resetSkippedVersion() -> Task<Void, Never>? {
        preferences.skippedUpdateVersion = nil
        skippedVersion = nil
        return checkForUpdates(userInitiated: false)
    }

    func handlePanelHidden() {
        guard let release = pendingIdleAutoInstall,
              automaticallyInstallUpdates,
              canAutoInstallSilently,
              !isBusy
        else {
            return
        }
        guard skippedVersion != release.version.description else {
            pendingIdleAutoInstall = nil
            return
        }
        availableRelease = release
        pendingIdleAutoInstall = nil
        installAvailableUpdate()
    }

    func openReleaseNotes() {
        guard let release = availableRelease else { return }
        NSWorkspace.shared.open(release.htmlURL)
    }

    // MARK: - Private helpers

    private func applyCheckResult(_ result: UpdateCheckResult, userInitiated: Bool) {
        switch result {
        case .upToDate(_, let latest):
            availableRelease = nil
            pendingIdleAutoInstall = nil
            setBannerRelease(nil)
            state = .upToDate(latest)

        case .available(let release):
            let versionString = release.version.description
            if !userInitiated && skippedVersion == versionString {
                availableRelease = nil
                pendingIdleAutoInstall = nil
                setBannerRelease(nil)
                state = .idle
                return
            }

            if !userInitiated && automaticallyInstallUpdates && canAutoInstallSilently {
                availableRelease = release
                state = .available(release)
                setBannerRelease(nil)
                if isPanelVisible() {
                    pendingIdleAutoInstall = release
                } else {
                    pendingIdleAutoInstall = nil
                    installAvailableUpdate()
                }
                return
            }

            availableRelease = release
            state = .available(release)
            pendingIdleAutoInstall = nil

            if userInitiated {
                preferences.snoozedUpdateUntil = nil
                setBannerRelease(release)
                onUserInitiatedUpdateAvailable?(release)
            } else if let snoozedUntil = preferences.snoozedUpdateUntil, now() < snoozedUntil {
                setBannerRelease(nil)
            } else {
                preferences.snoozedUpdateUntil = nil
                setBannerRelease(release)
            }
        }
    }

    private func maybeScheduleOrStartIdleAutoInstall() {
        guard automaticallyInstallUpdates,
              canAutoInstallSilently,
              !isBusy,
              let release = availableRelease,
              skippedVersion != release.version.description
        else {
            return
        }

        if isPanelVisible() {
            pendingIdleAutoInstall = release
            setBannerRelease(nil)
        } else {
            pendingIdleAutoInstall = nil
            installAvailableUpdate()
        }
    }

    private func setBannerRelease(_ release: ReleaseInfo?) {
        guard bannerRelease != release else { return }
        bannerRelease = release
        onBannerChanged?(release)
    }
}
