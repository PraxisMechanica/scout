import Combine
import Foundation

@MainActor
final class ScoutSettings: ObservableObject {
    enum Keys {
        static let replaceSpotlightCmdSpace = "scout.replaceSpotlightCmdSpace"
        static let enableOptionSpaceFallback = "scout.enableOptionSpaceFallback"
        static let restoreSpotlightOnQuit = "scout.restoreSpotlightOnQuit"
        static let hasShownFirstLaunchHUD = "scout.hasShownFirstLaunchHUD"
    }

    static let defaultReplaceSpotlightCmdSpace = false
    static let defaultEnableOptionSpaceFallback = true
    static let defaultRestoreSpotlightOnQuit = true
    static let defaultHasShownFirstLaunchHUD = false

    @Published var replaceSpotlightCmdSpace: Bool {
        didSet {
            userDefaults.set(replaceSpotlightCmdSpace, forKey: Keys.replaceSpotlightCmdSpace)
        }
    }

    @Published var enableOptionSpaceFallback: Bool {
        didSet {
            userDefaults.set(enableOptionSpaceFallback, forKey: Keys.enableOptionSpaceFallback)
        }
    }

    @Published var restoreSpotlightOnQuit: Bool {
        didSet {
            userDefaults.set(restoreSpotlightOnQuit, forKey: Keys.restoreSpotlightOnQuit)
        }
    }

    @Published var hasShownFirstLaunchHUD: Bool {
        didSet {
            userDefaults.set(hasShownFirstLaunchHUD, forKey: Keys.hasShownFirstLaunchHUD)
        }
    }

    var shouldBindOptionSpace: Bool {
        enableOptionSpaceFallback || !replaceSpotlightCmdSpace
    }

    private let userDefaults: UserDefaults

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
        userDefaults.register(defaults: [
            Keys.replaceSpotlightCmdSpace: Self.defaultReplaceSpotlightCmdSpace,
            Keys.enableOptionSpaceFallback: Self.defaultEnableOptionSpaceFallback,
            Keys.restoreSpotlightOnQuit: Self.defaultRestoreSpotlightOnQuit,
            Keys.hasShownFirstLaunchHUD: Self.defaultHasShownFirstLaunchHUD,
        ])
        self.replaceSpotlightCmdSpace = userDefaults.bool(forKey: Keys.replaceSpotlightCmdSpace)
        self.enableOptionSpaceFallback = userDefaults.bool(forKey: Keys.enableOptionSpaceFallback)
        self.restoreSpotlightOnQuit = userDefaults.bool(forKey: Keys.restoreSpotlightOnQuit)
        self.hasShownFirstLaunchHUD = userDefaults.bool(forKey: Keys.hasShownFirstLaunchHUD)
    }
}
