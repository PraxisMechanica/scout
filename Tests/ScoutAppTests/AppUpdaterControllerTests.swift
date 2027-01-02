import CryptoKit
import Foundation
import Testing
@testable import ScoutApp
@testable import ScoutCore

@MainActor
private final class InMemoryUpdatePreferences: UpdatePreferencesStoring {
    var automaticallyInstallUpdates: Bool = false
    var skippedUpdateVersion: String?
    var snoozedUpdateUntil: Date?
    var lastUpdateCheckAt: Date?
}

@MainActor
private final class StubHotkeyRegistrar: HotKeyRegistering {
    func register(enablePrimary: Bool, enableFallback: Bool) -> HotKeyRegistrationResult { .none }
    func unregisterAll() {}
}

@MainActor
private final class StubSymbolicStore: SymbolicHotKeyStoring {
    func currentSpotlightEntry() throws -> [String: Any]? { nil }
    func disableSpotlightCmdSpace() throws {}
    func restoreSpotlightEntry(_ entry: [String: Any]?) throws {}
}

@MainActor
private final class StubHotkeyPreferences: HotkeyPreferencesStoring {
    var cmdSpacePreference: CmdSpacePreference = .automatic
    var enableOptionSpaceFallback: Bool = true
    var restoreSpotlightOnQuit: Bool = true
    var spotlightOwnership: SpotlightOwnershipRecord?
}

private final class MutableReleaseFeedClient: ReleaseFeedClient, @unchecked Sendable {
    private let lock = NSLock()
    private var _releaseResult: Result<ReleaseInfo, Error>
    private var _downloadDelayNanoseconds: UInt64 = 0

    init(releaseResult: Result<ReleaseInfo, Error>) {
        self._releaseResult = releaseResult
    }

    func setReleaseResult(_ result: Result<ReleaseInfo, Error>) {
        lock.lock()
        _releaseResult = result
        lock.unlock()
    }

    func setDownloadDelay(nanoseconds: UInt64) {
        lock.lock()
        _downloadDelayNanoseconds = nanoseconds
        lock.unlock()
    }

    func fetchLatestRelease() async throws -> ReleaseInfo {
        let result = lock.withLock { _releaseResult }
        return try result.get()
    }

    func fetchText(from url: URL) async throws -> String {
        let result = lock.withLock { _releaseResult }
        let release = try result.get()
        let digest = SHA256.hash(data: Data("mock-zip-bytes".utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        return "\(digest)  \(release.zipAssetName)\n"
    }

    func downloadFile(from url: URL) async throws -> URL {
        let delay = lock.withLock { _downloadDelayNanoseconds }
        if delay > 0 {
            try await Task.sleep(nanoseconds: delay)
        }
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("scout-controller-test-\(UUID().uuidString).zip")
        try Data("mock-zip-bytes".utf8).write(to: tempURL)
        return tempURL
    }
}

private final class RecordingBundleUpdater: AppBundleUpdater, @unchecked Sendable {
    private let lock = NSLock()
    private var _installedVersions: [SemanticVersion] = []

    var installedVersions: [SemanticVersion] {
        lock.lock()
        defer { lock.unlock() }
        return _installedVersions
    }

    func install(
        zipURL: URL,
        expectedVersion: SemanticVersion,
        installedAppURL: URL,
        relaunch: Bool,
        onRequestTerminate: (@MainActor @Sendable () -> Void)?
    ) async throws {
        lock.withLock {
            _installedVersions.append(expectedVersion)
        }
        if relaunch {
            await onRequestTerminate?()
        }
    }
}

private func makeRelease(version: String) -> ReleaseInfo {
    let parsed = SemanticVersion(parsing: version)!
    return ReleaseInfo(
        version: parsed,
        tagName: parsed.tagString,
        htmlURL: URL(string: "https://github.com/PraxisMechanica/scout/releases/tag/\(parsed.tagString)")!,
        zipAssetName: "Scout-\(parsed.description)-universal.zip",
        zipAssetURL: URL(string: "https://github.com/PraxisMechanica/scout/releases/download/\(parsed.tagString)/Scout-\(parsed.description)-universal.zip")!,
        checksumsURL: URL(string: "https://github.com/PraxisMechanica/scout/releases/download/\(parsed.tagString)/SHA256SUMS.txt")!,
        releaseNotes: "Release notes for \(parsed.tagString)"
    )
}

@MainActor
private func waitUntil(
    iterations: Int = 100,
    condition: @escaping @MainActor () -> Bool
) async {
    for _ in 0..<iterations {
        if condition() { return }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
}

@Suite("AppUpdaterController")
struct AppUpdaterControllerTests {
    private let localSigning = SigningIdentityInfo.localCertificate(commonName: "Scout Local Dev")
    private let fakeBundleURL = URL(fileURLWithPath: "/Applications/Scout.app", isDirectory: true)

    @MainActor
    @Test("Background check surfaces HUD banner when auto-install is off and tracks lastCheckedAt")
    func backgroundCheckSurfacesBannerWhenAutoInstallOff() async {
        let release = makeRelease(version: "0.5.0")
        let feed = MutableReleaseFeedClient(releaseResult: .success(release))
        let bundleUpdater = RecordingBundleUpdater()
        let prefs = InMemoryUpdatePreferences()
        let fixedNow = Date(timeIntervalSince1970: 1_700_000_000)
        var bannerEvents: [ReleaseInfo?] = []

        let controller = AppUpdaterController(
            updater: AppUpdater(feedClient: feed, bundleUpdater: bundleUpdater),
            preferences: prefs,
            currentVersion: SemanticVersion(major: 0, minor: 4, patch: 0),
            signingInfo: localSigning,
            isBundledApp: true,
            bundleURL: fakeBundleURL,
            now: { fixedNow },
            onRequestTerminate: {}
        )
        controller.onBannerChanged = { bannerEvents.append($0) }

        await controller.checkForUpdates(userInitiated: false)?.value

        #expect(controller.state == .available(release))
        #expect(controller.bannerRelease == release)
        #expect(controller.lastCheckedAt == fixedNow)
        #expect(prefs.lastUpdateCheckAt == fixedNow)
        #expect(bannerEvents == [release])
        #expect(bundleUpdater.installedVersions.isEmpty)
    }

    @MainActor
    @Test("Defer snoozes banner for 24h while manual check ignores snooze and requests prompt")
    func deferSnoozeAndManualOverride() async {
        let release = makeRelease(version: "0.5.0")
        let feed = MutableReleaseFeedClient(releaseResult: .success(release))
        let prefs = InMemoryUpdatePreferences()
        var currentNow = Date(timeIntervalSince1970: 1_700_000_000)
        var promptedRelease: ReleaseInfo?

        let controller = AppUpdaterController(
            updater: AppUpdater(feedClient: feed, bundleUpdater: RecordingBundleUpdater()),
            preferences: prefs,
            currentVersion: SemanticVersion(major: 0, minor: 4, patch: 0),
            signingInfo: localSigning,
            isBundledApp: true,
            bundleURL: fakeBundleURL,
            now: { currentNow },
            onRequestTerminate: {}
        )
        controller.onUserInitiatedUpdateAvailable = { promptedRelease = $0 }

        await controller.checkForUpdates(userInitiated: false)?.value
        #expect(controller.bannerRelease == release)

        controller.deferUpdate()
        #expect(controller.bannerRelease == nil)
        #expect(controller.availableRelease == release)
        #expect(prefs.snoozedUpdateUntil == currentNow.addingTimeInterval(86_400))

        // Within 24h window: background check stays quiet.
        currentNow = currentNow.addingTimeInterval(3_600)
        await controller.checkForUpdates(userInitiated: false)?.value
        #expect(controller.bannerRelease == nil)
        #expect(controller.availableRelease == release)
        #expect(promptedRelease == nil)

        // Manual check ignores snooze and opens prompt.
        await controller.checkForUpdates(userInitiated: true)?.value
        #expect(controller.bannerRelease == release)
        #expect(prefs.snoozedUpdateUntil == nil)
        #expect(promptedRelease == release)

        // Snooze again, advance past 24h: background check surfaces banner again.
        controller.deferUpdate()
        currentNow = currentNow.addingTimeInterval(86_401)
        await controller.checkForUpdates(userInitiated: false)?.value
        #expect(controller.bannerRelease == release)
        #expect(prefs.snoozedUpdateUntil == nil)
    }

    @MainActor
    @Test("Skip hides current version from background checks, surfaces newer version, and resets cleanly")
    func skipNewerVersionAndReset() async {
        let v050 = makeRelease(version: "0.5.0")
        let v051 = makeRelease(version: "0.5.1")
        let feed = MutableReleaseFeedClient(releaseResult: .success(v050))
        let prefs = InMemoryUpdatePreferences()

        let controller = AppUpdaterController(
            updater: AppUpdater(feedClient: feed, bundleUpdater: RecordingBundleUpdater()),
            preferences: prefs,
            currentVersion: SemanticVersion(major: 0, minor: 4, patch: 0),
            signingInfo: localSigning,
            isBundledApp: true,
            bundleURL: fakeBundleURL,
            onRequestTerminate: {}
        )

        await controller.checkForUpdates(userInitiated: false)?.value
        #expect(controller.bannerRelease == v050)

        controller.skipAvailableUpdate()
        #expect(controller.skippedVersion == "0.5.0")
        #expect(prefs.skippedUpdateVersion == "0.5.0")
        #expect(controller.bannerRelease == nil)
        #expect(controller.availableRelease == nil)
        #expect(controller.state == .idle)

        // Subsequent background check for the same version stays silent.
        await controller.checkForUpdates(userInitiated: false)?.value
        #expect(controller.bannerRelease == nil)
        #expect(controller.availableRelease == nil)
        #expect(controller.state == .idle)

        // Reset restores prompting for v0.5.0.
        await controller.resetSkippedVersion()?.value
        #expect(controller.skippedVersion == nil)
        #expect(prefs.skippedUpdateVersion == nil)
        #expect(controller.bannerRelease == v050)

        // Skip v0.5.0 again, then publish v0.5.1: newer version surfaces immediately.
        controller.skipAvailableUpdate()
        feed.setReleaseResult(.success(v051))
        await controller.checkForUpdates(userInitiated: false)?.value
        #expect(controller.bannerRelease == v051)
        #expect(controller.availableRelease == v051)
    }

    @MainActor
    @Test("Auto-install runs silently when stable-signed and panel is hidden")
    func autoInstallWhenHiddenAndStableSigned() async {
        let release = makeRelease(version: "0.5.0")
        let feed = MutableReleaseFeedClient(releaseResult: .success(release))
        let bundleUpdater = RecordingBundleUpdater()
        let prefs = InMemoryUpdatePreferences()
        prefs.automaticallyInstallUpdates = true
        var terminated = false

        let controller = AppUpdaterController(
            updater: AppUpdater(feedClient: feed, bundleUpdater: bundleUpdater),
            preferences: prefs,
            currentVersion: SemanticVersion(major: 0, minor: 4, patch: 0),
            signingInfo: localSigning,
            isBundledApp: true,
            bundleURL: fakeBundleURL,
            onRequestTerminate: { terminated = true }
        )
        controller.setPanelVisibilityProvider { false }

        await controller.checkForUpdates(userInitiated: false)?.value
        await waitUntil { terminated }

        #expect(controller.bannerRelease == nil)
        #expect(bundleUpdater.installedVersions == [release.version])
        #expect(terminated)
    }

    @MainActor
    @Test("Auto-install defers while panel is visible and runs on handlePanelHidden")
    func autoInstallDefersUntilPanelHidden() async {
        let release = makeRelease(version: "0.5.0")
        let feed = MutableReleaseFeedClient(releaseResult: .success(release))
        let bundleUpdater = RecordingBundleUpdater()
        let prefs = InMemoryUpdatePreferences()
        prefs.automaticallyInstallUpdates = true
        var panelVisible = true
        var terminated = false

        let controller = AppUpdaterController(
            updater: AppUpdater(feedClient: feed, bundleUpdater: bundleUpdater),
            preferences: prefs,
            currentVersion: SemanticVersion(major: 0, minor: 4, patch: 0),
            signingInfo: localSigning,
            isBundledApp: true,
            bundleURL: fakeBundleURL,
            onRequestTerminate: { terminated = true }
        )
        controller.setPanelVisibilityProvider { panelVisible }

        await controller.checkForUpdates(userInitiated: false)?.value
        #expect(controller.bannerRelease == nil)
        #expect(controller.hasPendingIdleAutoInstall)
        #expect(bundleUpdater.installedVersions.isEmpty)
        #expect(!terminated)

        panelVisible = false
        controller.handlePanelHidden()
        await waitUntil { terminated }

        #expect(!controller.hasPendingIdleAutoInstall)
        #expect(bundleUpdater.installedVersions == [release.version])
        #expect(terminated)
    }

    @MainActor
    @Test("Auto-install never runs silently for ad-hoc signed builds and surfaces HUD banner instead")
    func autoInstallBlockedForAdHocBuild() async {
        let release = makeRelease(version: "0.5.0")
        let feed = MutableReleaseFeedClient(releaseResult: .success(release))
        let bundleUpdater = RecordingBundleUpdater()
        let prefs = InMemoryUpdatePreferences()
        prefs.automaticallyInstallUpdates = true
        var terminated = false

        let controller = AppUpdaterController(
            updater: AppUpdater(feedClient: feed, bundleUpdater: bundleUpdater),
            preferences: prefs,
            currentVersion: SemanticVersion(major: 0, minor: 4, patch: 0),
            signingInfo: .adHoc,
            isBundledApp: true,
            bundleURL: fakeBundleURL,
            onRequestTerminate: { terminated = true }
        )
        controller.setPanelVisibilityProvider { false }

        await controller.checkForUpdates(userInitiated: false)?.value

        #expect(!controller.canAutoInstallSilently)
        #expect(controller.bannerRelease == release)
        #expect(bundleUpdater.installedVersions.isEmpty)
        #expect(!terminated)
    }

    @MainActor
    @Test("Enabling auto-install with a pending update schedules idle install when hidden")
    func enablingAutoInstallTriggersPendingInstall() async {
        let release = makeRelease(version: "0.5.0")
        let feed = MutableReleaseFeedClient(releaseResult: .success(release))
        let bundleUpdater = RecordingBundleUpdater()
        let prefs = InMemoryUpdatePreferences()
        var terminated = false

        let controller = AppUpdaterController(
            updater: AppUpdater(feedClient: feed, bundleUpdater: bundleUpdater),
            preferences: prefs,
            currentVersion: SemanticVersion(major: 0, minor: 4, patch: 0),
            signingInfo: localSigning,
            isBundledApp: true,
            bundleURL: fakeBundleURL,
            onRequestTerminate: { terminated = true }
        )
        controller.setPanelVisibilityProvider { false }

        await controller.checkForUpdates(userInitiated: false)?.value
        #expect(controller.bannerRelease == release)
        #expect(bundleUpdater.installedVersions.isEmpty)

        controller.automaticallyInstallUpdates = true
        await waitUntil { terminated }

        #expect(prefs.automaticallyInstallUpdates)
        #expect(controller.bannerRelease == nil)
        #expect(bundleUpdater.installedVersions == [release.version])
        #expect(terminated)
    }

    @MainActor
    @Test("Cancel restores available state during download without modifying bundle")
    func cancelInstallRestoresAvailableState() async {
        let release = makeRelease(version: "0.5.0")
        let feed = MutableReleaseFeedClient(releaseResult: .success(release))
        feed.setDownloadDelay(nanoseconds: 5_000_000_000)
        let bundleUpdater = RecordingBundleUpdater()

        let controller = AppUpdaterController(
            updater: AppUpdater(feedClient: feed, bundleUpdater: bundleUpdater),
            preferences: InMemoryUpdatePreferences(),
            currentVersion: SemanticVersion(major: 0, minor: 4, patch: 0),
            signingInfo: localSigning,
            isBundledApp: true,
            bundleURL: fakeBundleURL,
            onRequestTerminate: {}
        )

        await controller.checkForUpdates(userInitiated: false)?.value
        #expect(controller.state == .available(release))

        let installTask = controller.installAvailableUpdate()
        #expect(controller.isInstalling)
        #expect(controller.canCancelInstall)

        controller.cancelInstall()
        await installTask?.value

        #expect(controller.state == .available(release))
        #expect(controller.availableRelease == release)
        #expect(bundleUpdater.installedVersions.isEmpty)
    }

    @MainActor
    @Test("Background check failures stay quiet while manual checks report failure")
    func backgroundVsManualFailureHandling() async {
        let feed = MutableReleaseFeedClient(releaseResult: .failure(AppUpdaterError.httpError(statusCode: 503)))
        let controller = AppUpdaterController(
            updater: AppUpdater(feedClient: feed, bundleUpdater: RecordingBundleUpdater()),
            preferences: InMemoryUpdatePreferences(),
            currentVersion: SemanticVersion(major: 0, minor: 4, patch: 0),
            signingInfo: localSigning,
            isBundledApp: true,
            bundleURL: fakeBundleURL,
            onRequestTerminate: {}
        )

        await controller.checkForUpdates(userInitiated: false)?.value
        #expect(controller.state == .idle)

        await controller.checkForUpdates(userInitiated: true)?.value
        #expect(controller.state == .failed(AppUpdaterError.httpError(statusCode: 503).localizedDescription))
    }

    @MainActor
    @Test("SearchViewModel update banner sits below spotlight/FDA priority and resizes panel height")
    func searchViewModelUpdateBannerPriorityAndHeight() throws {
        let engine = try SearchEngine(
            config: SearchConfig(
                roots: [],
                excludedDirectoryNames: [],
                excludedPathPrefixes: [],
                databasePath: ":memory:",
                maxDepth: 1,
                maxIndexedItems: 10,
                enableVectorSearch: false,
                enableSystemSettings: false
            )
        )
        let vm = SearchViewModel(
            engine: engine,
            hotkeyCoordinator: ScoutHotkeyCoordinator(
                registrar: StubHotkeyRegistrar(),
                store: StubSymbolicStore(),
                preferences: StubHotkeyPreferences()
            ),
            openURL: { _ in true },
            revealURLs: { _ in },
            copyText: { _ in }
        )

        let compactHeight = SearchHUDLayout.searchBarHeight
            + SearchHUDLayout.hairlineHeight
            + SearchHUDLayout.footerHeight
        let withBannerHeight = compactHeight
            + SearchHUDLayout.hairlineHeight
            + SearchHUDLayout.bannerHeight

        var reportedHeights: [CGFloat] = []
        vm.onDesiredHeightChanged = { reportedHeights.append($0) }

        vm.dismissedSpotlightBanner = true
        #expect(vm.activeBanner == nil)
        #expect(vm.desiredPanelHeight == compactHeight)

        // Setting update version shows banner and expands height.
        vm.setAvailableUpdateVersion("0.5.0")
        #expect(vm.activeBanner == .updateAvailable("0.5.0"))
        #expect(vm.desiredPanelHeight == withBannerHeight)
        #expect(reportedHeights.last == withBannerHeight)

        // Higher-priority fullDiskAccess banner supersedes update banner.
        vm.inaccessibleRoots = ["/Users/test/Desktop"]
        vm.dismissedAccessBanner = false
        #expect(vm.activeBanner == .fullDiskAccess)

        // Dismissing FDA banner reveals update banner again.
        vm.dismissAccessBannerAction()
        #expect(vm.activeBanner == .updateAvailable("0.5.0"))
        #expect(vm.desiredPanelHeight == withBannerHeight)

        // Deferring/skipping clears update version and collapses height.
        vm.setAvailableUpdateVersion(nil)
        #expect(vm.activeBanner == nil)
        #expect(vm.desiredPanelHeight == compactHeight)
        #expect(reportedHeights.last == compactHeight)
    }
}
