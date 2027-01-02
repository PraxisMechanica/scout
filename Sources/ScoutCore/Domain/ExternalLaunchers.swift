import Foundation

// MARK: - External Launcher Catalog & Search Tab Model

public struct ExternalLauncher: Sendable, Hashable, Identifiable {
    public let id: String
    public let displayName: String
    public let bundleIdentifiers: [String]
    /// Bundle filenames relative to `/Applications` or `~/Applications` (e.g. `"Raycast.app"`).
    public let fallbackAppPaths: [String]

    public init(
        id: String,
        displayName: String,
        bundleIdentifiers: [String],
        fallbackAppPaths: [String]
    ) {
        self.id = id
        self.displayName = displayName
        self.bundleIdentifiers = bundleIdentifiers
        self.fallbackAppPaths = fallbackAppPaths
    }

    public static let knownMacOSLaunchers: [ExternalLauncher] = [
        ExternalLauncher(
            id: "raycast",
            displayName: "Raycast",
            bundleIdentifiers: ["com.raycast.macos"],
            fallbackAppPaths: ["Raycast.app"]
        ),
        ExternalLauncher(
            id: "alfred",
            displayName: "Alfred",
            bundleIdentifiers: [
                "com.runningwithcrayons.Alfred",
                "com.runningwithcrayons.Alfred-3",
            ],
            fallbackAppPaths: ["Alfred 5.app", "Alfred 4.app", "Alfred.app"]
        ),
        ExternalLauncher(
            id: "launchbar",
            displayName: "LaunchBar",
            bundleIdentifiers: ["at.obdev.LaunchBar"],
            fallbackAppPaths: ["LaunchBar.app"]
        ),
        ExternalLauncher(
            id: "monarch",
            displayName: "Monarch",
            bundleIdentifiers: ["com.monarchlauncher.Monarch"],
            fallbackAppPaths: ["Monarch.app"]
        ),
        ExternalLauncher(
            id: "quicksilver",
            displayName: "Quicksilver",
            bundleIdentifiers: ["com.blacktree.Quicksilver"],
            fallbackAppPaths: ["Quicksilver.app"]
        ),
        ExternalLauncher(
            id: "sol",
            displayName: "Sol",
            bundleIdentifiers: ["com.ospfranco.sol"],
            fallbackAppPaths: ["Sol.app"]
        ),
    ]
}

public enum SearchTab: Sendable, Hashable, Identifiable {
    case scout
    case spotlight
    case external(ExternalLauncher)

    public var id: String {
        switch self {
        case .scout:
            return "scout"
        case .spotlight:
            return "spotlight"
        case let .external(launcher):
            return "external:\(launcher.id)"
        }
    }

    public var displayName: String {
        switch self {
        case .scout:
            return "Scout"
        case .spotlight:
            return "Spotlight"
        case let .external(launcher):
            return launcher.displayName
        }
    }

    public var isExternal: Bool {
        if case .external = self {
            return true
        }
        return false
    }
}

public protocol LauncherAvailabilityChecking: Sendable {
    func installedURL(for launcher: ExternalLauncher) -> URL?
}

public struct InstalledLauncherRegistry: Sendable {
    public let catalog: [ExternalLauncher]

    public init(catalog: [ExternalLauncher] = ExternalLauncher.knownMacOSLaunchers) {
        self.catalog = catalog
    }

    public func installedLaunchers(using checker: any LauncherAvailabilityChecking) -> [ExternalLauncher] {
        catalog.filter { checker.installedURL(for: $0) != nil }
    }

    public func availableTabs(using checker: any LauncherAvailabilityChecking) -> [SearchTab] {
        var tabs: [SearchTab] = [.scout, .spotlight]
        for launcher in installedLaunchers(using: checker) {
            tabs.append(.external(launcher))
        }
        return tabs
    }
}
