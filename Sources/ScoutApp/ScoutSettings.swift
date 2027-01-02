import Combine
import Foundation
import ScoutCore

@MainActor
protocol UpdatePreferencesStoring: AnyObject {
    var automaticallyInstallUpdates: Bool { get set }
    var skippedUpdateVersion: String? { get set }
    var snoozedUpdateUntil: Date? { get set }
    var lastUpdateCheckAt: Date? { get set }
}

@MainActor
final class ScoutSettings: ObservableObject, HotkeyPreferencesStoring, UpdatePreferencesStoring {
    enum Keys {
        static let cmdSpacePreference = "scout.cmdSpacePreference"
        static let legacyReplaceSpotlightCmdSpace = "scout.replaceSpotlightCmdSpace"
        static let spotlightOwnership = "scout.spotlightOwnership"
        static let enableOptionSpaceFallback = "scout.enableOptionSpaceFallback"
        static let restoreSpotlightOnQuit = "scout.restoreSpotlightOnQuit"
        static let hasShownFirstLaunchHUD = "scout.hasShownFirstLaunchHUD"
        static let automaticallyInstallUpdates = "scout.automaticallyInstallUpdates"
        static let skippedUpdateVersion = "scout.skippedUpdateVersion"
        static let snoozedUpdateUntil = "scout.snoozedUpdateUntil"
        static let lastUpdateCheckAt = "scout.lastUpdateCheckAt"
    }

    static let defaultEnableOptionSpaceFallback = true
    static let defaultRestoreSpotlightOnQuit = true
    static let defaultHasShownFirstLaunchHUD = false
    static let defaultAutomaticallyInstallUpdates = false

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

    @Published var automaticallyInstallUpdates: Bool {
        didSet {
            userDefaults.set(automaticallyInstallUpdates, forKey: Keys.automaticallyInstallUpdates)
        }
    }

    @Published var skippedUpdateVersion: String? {
        didSet {
            if let skippedUpdateVersion {
                userDefaults.set(skippedUpdateVersion, forKey: Keys.skippedUpdateVersion)
            } else {
                userDefaults.removeObject(forKey: Keys.skippedUpdateVersion)
            }
        }
    }

    @Published var snoozedUpdateUntil: Date? {
        didSet {
            if let snoozedUpdateUntil {
                userDefaults.set(snoozedUpdateUntil, forKey: Keys.snoozedUpdateUntil)
            } else {
                userDefaults.removeObject(forKey: Keys.snoozedUpdateUntil)
            }
        }
    }

    @Published var lastUpdateCheckAt: Date? {
        didSet {
            if let lastUpdateCheckAt {
                userDefaults.set(lastUpdateCheckAt, forKey: Keys.lastUpdateCheckAt)
            } else {
                userDefaults.removeObject(forKey: Keys.lastUpdateCheckAt)
            }
        }
    }

    private let userDefaults: UserDefaults

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
        userDefaults.register(defaults: [
            Keys.enableOptionSpaceFallback: Self.defaultEnableOptionSpaceFallback,
            Keys.restoreSpotlightOnQuit: Self.defaultRestoreSpotlightOnQuit,
            Keys.hasShownFirstLaunchHUD: Self.defaultHasShownFirstLaunchHUD,
            Keys.automaticallyInstallUpdates: Self.defaultAutomaticallyInstallUpdates,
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
        self.automaticallyInstallUpdates = userDefaults.bool(forKey: Keys.automaticallyInstallUpdates)
        self.skippedUpdateVersion = userDefaults.string(forKey: Keys.skippedUpdateVersion)
        self.snoozedUpdateUntil = userDefaults.object(forKey: Keys.snoozedUpdateUntil) as? Date
        self.lastUpdateCheckAt = userDefaults.object(forKey: Keys.lastUpdateCheckAt) as? Date
    }
}
