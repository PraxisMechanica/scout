import AppKit
import Foundation
import ScoutCore

@MainActor
final class AppUpdaterController: ObservableObject {
    enum UpdateState: Equatable {
        case idle
        case checking
        case upToDate(SemanticVersion)
        case available(ReleaseInfo)
        case installing(UpdateInstallStage)
        case failed(String)
    }

    @Published private(set) var state: UpdateState = .idle
    let currentVersion: SemanticVersion
    let signingInfo: SigningIdentityInfo
    let isBundledApp: Bool

    private let updater: AppUpdater
    private let bundleURL: URL
    private var activeTask: Task<Void, Never>?

    init(bundle: Bundle = .main) {
        let versionString = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
        let version = SemanticVersion(parsing: versionString) ?? SemanticVersion(major: 0, minor: 1, patch: 0)
        self.currentVersion = version
        self.bundleURL = bundle.bundleURL
        self.isBundledApp = bundle.bundleURL.pathExtension == "app"
        self.signingInfo = self.isBundledApp ? AppUpdater.inspectBundleSignature(at: bundle.bundleURL) : .unsigned
        self.updater = AppUpdater(currentVersion: version)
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
            "Version v\(release.version.description) is available."
        case .installing(let stage):
            switch stage {
            case .downloading:
                "Downloading update…"
            case .verifying:
                "Verifying checksum and signature…"
            case .installing:
                "Installing update…"
            case .relaunching:
                "Relaunching Scout…"
            }
        case .failed(let message):
            message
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

    var availableRelease: ReleaseInfo? {
        if case .available(let release) = state {
            return release
        }
        return nil
    }

    func checkForUpdates() {
        guard !isBusy else { return }
        state = .checking
        let version = currentVersion
        let updater = self.updater

        activeTask?.cancel()
        activeTask = Task { [weak self] in
            do {
                let result = try await updater.checkForUpdates(currentVersion: version)
                guard let self, !Task.isCancelled else { return }
                switch result {
                case .upToDate(_, let latest):
                    self.state = .upToDate(latest)
                case .available(let release):
                    self.state = .available(release)
                }
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.state = .failed(error.localizedDescription)
            }
        }
    }

    func installAvailableUpdate() {
        guard let release = availableRelease, isBundledApp else { return }
        state = .installing(.downloading)
        let updater = self.updater
        let appURL = self.bundleURL

        activeTask?.cancel()
        activeTask = Task { [weak self] in
            do {
                try await updater.downloadAndInstall(
                    release: release,
                    installedAppURL: appURL,
                    onStageChange: { [weak self] stage in
                        self?.state = .installing(stage)
                    },
                    onRequestTerminate: {
                        NSApp.terminate(nil)
                    }
                )
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.state = .failed(error.localizedDescription)
            }
        }
    }

    func openReleaseNotes() {
        guard let release = availableRelease else { return }
        NSWorkspace.shared.open(release.htmlURL)
    }
}
