import AppKit
import Foundation
import ScoutCore

struct WorkspaceLauncherChecker: LauncherAvailabilityChecking {
    func installedURL(for launcher: ExternalLauncher) -> URL? {
        for bundleID in launcher.bundleIdentifiers {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                return url
            }
        }

        let fileManager = FileManager.default
        let home = fileManager.homeDirectoryForCurrentUser.path
        for relPath in launcher.fallbackAppPaths {
            let systemCandidate = "/Applications/\(relPath)"
            if fileManager.fileExists(atPath: systemCandidate) {
                return URL(fileURLWithPath: systemCandidate)
            }
            let userCandidate = "\(home)/Applications/\(relPath)"
            if fileManager.fileExists(atPath: userCandidate) {
                return URL(fileURLWithPath: userCandidate)
            }
        }

        return nil
    }
}

@MainActor
enum ExternalLauncherHelper {
    static let defaultRegistry = InstalledLauncherRegistry()

    static func availableTabs() -> [SearchTab] {
        defaultRegistry.availableTabs(using: WorkspaceLauncherChecker())
    }

    static func installedURL(for launcher: ExternalLauncher) -> URL? {
        WorkspaceLauncherChecker().installedURL(for: launcher)
    }

    @discardableResult
    static func openLauncher(_ launcher: ExternalLauncher, copyingQuery query: String) -> Bool {
        guard let url = installedURL(for: launcher) else {
            return false
        }

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(trimmed, forType: .string)
        }

        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        return true
    }

    static func openFinderSpotlight(query: String) {
        NSWorkspace.shared.showSearchResults(forQueryString: query)
    }
}
