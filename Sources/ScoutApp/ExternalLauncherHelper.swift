import AppKit
import Foundation

@MainActor
enum ExternalLauncherHelper {
    private static let raycastBundleIdentifier = "com.raycast.macos"

    static func raycastAppURL() -> URL? {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: raycastBundleIdentifier) {
            return url
        }

        let candidates = [
            URL(fileURLWithPath: "/Applications/Raycast.app"),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/Raycast.app"),
        ]
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    static var isRaycastInstalled: Bool {
        raycastAppURL() != nil
    }

    @discardableResult
    static func openRaycast(copyingQuery query: String) -> Bool {
        guard let appURL = raycastAppURL() else {
            return false
        }

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(trimmed, forType: .string)
        }

        NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration())
        return true
    }

    static func openFinderSpotlight(query: String) {
        NSWorkspace.shared.showSearchResults(forQueryString: query)
    }
}
