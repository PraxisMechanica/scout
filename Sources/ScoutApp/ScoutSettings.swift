import Combine
import Foundation

@MainActor
final class ScoutSettings: ObservableObject {
    enum Keys {
        static let replaceSpotlightCmdSpace = "scout.replaceSpotlightCmdSpace"
        static let rebindSpotlightToOptionSpace = "scout.rebindSpotlightToOptionSpace"
        static let enableOptionSpaceFallback = "scout.enableOptionSpaceFallback"
        static let restoreSpotlightOnQuit = "scout.restoreSpotlightOnQuit"
        static let hasShownFirstLaunchHUD = "scout.hasShownFirstLaunchHUD"
    }

    static let defaultReplaceSpotlightCmdSpace = false
    static let defaultRebindSpotlightToOptionSpace = true
    static let defaultEnableOptionSpaceFallback = true
    static let defaultRestoreSpotlightOnQuit = true
    static let defaultHasShownFirstLaunchHUD = false

    @Published var replaceSpotlightCmdSpace: Bool {
        didSet {
            userDefaults.set(replaceSpotlightCmdSpace, forKey: Keys.replaceSpotlightCmdSpace)
        }
    }

    @Published var rebindSpotlightToOptionSpace: Bool {
        didSet {
            userDefaults.set(rebindSpotlightToOptionSpace, forKey: Keys.rebindSpotlightToOptionSpace)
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
        if replaceSpotlightCmdSpace && rebindSpotlightToOptionSpace {
            return false
        }
        if !replaceSpotlightCmdSpace {
            return true
        }
        return enableOptionSpaceFallback
    }

    private let userDefaults: UserDefaults

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
        userDefaults.register(defaults: [
            Keys.replaceSpotlightCmdSpace: Self.defaultReplaceSpotlightCmdSpace,
            Keys.rebindSpotlightToOptionSpace: Self.defaultRebindSpotlightToOptionSpace,
            Keys.enableOptionSpaceFallback: Self.defaultEnableOptionSpaceFallback,
            Keys.restoreSpotlightOnQuit: Self.defaultRestoreSpotlightOnQuit,
            Keys.hasShownFirstLaunchHUD: Self.defaultHasShownFirstLaunchHUD,
        ])
        self.replaceSpotlightCmdSpace = userDefaults.bool(forKey: Keys.replaceSpotlightCmdSpace)
        self.rebindSpotlightToOptionSpace = userDefaults.bool(forKey: Keys.rebindSpotlightToOptionSpace)
        self.enableOptionSpaceFallback = userDefaults.bool(forKey: Keys.enableOptionSpaceFallback)
        self.restoreSpotlightOnQuit = userDefaults.bool(forKey: Keys.restoreSpotlightOnQuit)
        self.hasShownFirstLaunchHUD = userDefaults.bool(forKey: Keys.hasShownFirstLaunchHUD)
    }
}
