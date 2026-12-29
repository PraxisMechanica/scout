import Combine
import Foundation
import ScoutCore

@MainActor
final class ScoutSettings: ObservableObject, HotkeyPreferencesStoring {
    enum Keys {
        static let cmdSpacePreference = "scout.cmdSpacePreference"
        static let legacyReplaceSpotlightCmdSpace = "scout.replaceSpotlightCmdSpace"
        static let spotlightOwnership = "scout.spotlightOwnership"
        static let enableOptionSpaceFallback = "scout.enableOptionSpaceFallback"
        static let restoreSpotlightOnQuit = "scout.restoreSpotlightOnQuit"
        static let hasShownFirstLaunchHUD = "scout.hasShownFirstLaunchHUD"
    }

    static let defaultEnableOptionSpaceFallback = true
    static let defaultRestoreSpotlightOnQuit = true
    static let defaultHasShownFirstLaunchHUD = false

    @Published var cmdSpacePreference: CmdSpacePreference {
        didSet {
            userDefaults.set(cmdSpacePreference.rawValue, forKey: Keys.cmdSpacePreference)
        }
    }

    @Published var spotlightOwnership: SpotlightOwnershipRecord? {
        didSet {
            if let spotlightOwnership, let data = try? JSONEncoder().encode(spotlightOwnership) {
                userDefaults.set(data, forKey: Keys.spotlightOwnership)
            } else {
                userDefaults.removeObject(forKey: Keys.spotlightOwnership)
            }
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

    private let userDefaults: UserDefaults

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
        userDefaults.register(defaults: [
            Keys.enableOptionSpaceFallback: Self.defaultEnableOptionSpaceFallback,
            Keys.restoreSpotlightOnQuit: Self.defaultRestoreSpotlightOnQuit,
            Keys.hasShownFirstLaunchHUD: Self.defaultHasShownFirstLaunchHUD,
        ])

        let legacy: Bool? = userDefaults.object(forKey: Keys.legacyReplaceSpotlightCmdSpace) != nil
            ? userDefaults.bool(forKey: Keys.legacyReplaceSpotlightCmdSpace) : nil
        self.cmdSpacePreference = CmdSpacePreference.resolve(
            raw: userDefaults.string(forKey: Keys.cmdSpacePreference),
            legacyReplaceSpotlight: legacy
        )

        if let data = userDefaults.data(forKey: Keys.spotlightOwnership),
           let record = try? JSONDecoder().decode(SpotlightOwnershipRecord.self, from: data)
        {
            self.spotlightOwnership = record
        } else {
            self.spotlightOwnership = nil
        }

        self.enableOptionSpaceFallback = userDefaults.bool(forKey: Keys.enableOptionSpaceFallback)
        self.restoreSpotlightOnQuit = userDefaults.bool(forKey: Keys.restoreSpotlightOnQuit)
        self.hasShownFirstLaunchHUD = userDefaults.bool(forKey: Keys.hasShownFirstLaunchHUD)
    }
}
