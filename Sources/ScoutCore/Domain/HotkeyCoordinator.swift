import Foundation

public enum SpotlightHotKeyConstants {
    public static let domain = "com.apple.symbolichotkeys"
    public static let symbolicHotKeysKey = "AppleSymbolicHotKeys"
    public static let spotlightHotKeyID = "64"
    public static let spaceASCII = 32
    public static let spaceKeyCode = 49
    public static let commandModifierRaw = 1_048_576
    public static let standardType = "standard"
    static let relevantModifierMask = (1 << 17) | (1 << 18) | (1 << 19) | commandModifierRaw
}

public enum CmdSpacePreference: String, Codable, Sendable, Equatable {
    case automatic, explicitlyEnabled, explicitlyDisabled

    public static func resolve(raw: String?, legacyReplaceSpotlight: Bool?) -> Self {
        if let raw, let parsed = Self(rawValue: raw) { return parsed }
        return legacyReplaceSpotlight.map { $0 ? .explicitlyEnabled : .explicitlyDisabled } ?? .automatic
    }
}

public enum SpotlightHotKeyState: Sendable, Equatable {
    case enabledCmdSpace, disabled, rebound
    public var isAvailableForScout: Bool { self != .enabledCmdSpace }
}

/// Persisted ownership record written only when Scout itself disables Spotlight key `"64"`.
public struct SpotlightOwnershipRecord: Codable, Sendable, Equatable {
    public let didScoutDisableSpotlight: Bool
    public let priorEntryData: Data?
    public init(didScoutDisableSpotlight: Bool, priorEntryData: Data?) {
        self.didScoutDisableSpotlight = didScoutDisableSpotlight; self.priorEntryData = priorEntryData
    }
}

public struct HotKeyRegistrationResult: Sendable, Equatable {
    public static let eventHotKeyExistsError: Int32 = -9878
    public static let none = Self(isPrimaryRegistered: false, isFallbackRegistered: false)
    public let isPrimaryRegistered, isFallbackRegistered: Bool
    public let primaryStatus, fallbackStatus: Int32

    public init(isPrimaryRegistered: Bool, isFallbackRegistered: Bool, primaryStatus: Int32 = 0, fallbackStatus: Int32 = 0) {
        self.isPrimaryRegistered = isPrimaryRegistered; self.isFallbackRegistered = isFallbackRegistered
        self.primaryStatus = primaryStatus; self.fallbackStatus = fallbackStatus
    }

    public var primaryConflicted: Bool { !isPrimaryRegistered && primaryStatus == Self.eventHotKeyExistsError }
}

public struct HotkeyCoordinatorState: Sendable, Equatable {
    public let preference: CmdSpacePreference
    public let spotlightState: SpotlightHotKeyState
    public let ownsSpotlightDisable, isPrimaryRegistered, isFallbackRegistered: Bool
    public let lastError: String?
    public var activeShortcutLabel: String { isPrimaryRegistered ? "⌘Space" : (isFallbackRegistered ? "⌥Space" : "None") }
}

public enum SpotlightHotKeyPlist {
    public static func defaultSpotlightEntry(enabled: Bool) -> [String: Any] {
        [
            "enabled": enabled,
            "value": [
                "parameters": [SpotlightHotKeyConstants.spaceASCII, SpotlightHotKeyConstants.spaceKeyCode, SpotlightHotKeyConstants.commandModifierRaw],
                "type": SpotlightHotKeyConstants.standardType,
            ] as [String: Any],
        ]
    }

    public static func classify(spotlightEntry entry: [String: Any]?) -> SpotlightHotKeyState {
        guard let entry else { return .enabledCmdSpace }
        guard boolValue(entry["enabled"]) ?? true else { return .disabled }
        guard let value = entry["value"] as? [String: Any],
              let params = value["parameters"] as? [Any], params.count >= 3,
              let keyCode = intValue(params[1]), let mods = intValue(params[2])
        else { return .enabledCmdSpace }
        guard keyCode == SpotlightHotKeyConstants.spaceKeyCode, mods >= 0 else { return .rebound }
        return (mods & SpotlightHotKeyConstants.relevantModifierMask) == SpotlightHotKeyConstants.commandModifierRaw
            ? .enabledCmdSpace : .rebound
    }

    public static func isScoutDisabledEntry(_ entry: [String: Any]) -> Bool {
        NSDictionary(dictionary: entry).isEqual(to: defaultSpotlightEntry(enabled: false))
    }

    public static func extractSpotlightEntry(from hotKeys: [String: Any]) throws -> [String: Any]? {
        guard let raw = hotKeys[SpotlightHotKeyConstants.spotlightHotKeyID] else { return nil }
        guard let entry = raw as? [String: Any] else { throw CocoaError(.propertyListReadCorrupt) }
        return entry
    }

    public static func encodeEntry(_ entry: [String: Any]) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: entry, format: .binary, options: 0)
    }
    public static func decodeEntry(_ data: Data) throws -> [String: Any] {
        guard let dict = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            throw CocoaError(.propertyListReadCorrupt)
        }
        return dict
    }
    private static func boolValue(_ value: Any?) -> Bool? { (value as? Bool) ?? (value as? NSNumber)?.boolValue }
    private static func intValue(_ value: Any?) -> Int? { (value as? Int) ?? (value as? NSNumber)?.intValue }
}

@MainActor public protocol HotKeyRegistering: AnyObject {
    @discardableResult func register(enablePrimary: Bool, enableFallback: Bool) -> HotKeyRegistrationResult
    func unregisterAll()
}
@MainActor public protocol SymbolicHotKeyStoring: AnyObject {
    func currentSpotlightEntry() throws -> [String: Any]?
    func disableSpotlightCmdSpace() throws
    func restoreSpotlightEntry(_ entry: [String: Any]?) throws
}
@MainActor public protocol HotkeyPreferencesStoring: AnyObject {
    var cmdSpacePreference: CmdSpacePreference { get set }
    var enableOptionSpaceFallback: Bool { get set }
    var restoreSpotlightOnQuit: Bool { get set }
    var spotlightOwnership: SpotlightOwnershipRecord? { get set }
}

/// `@MainActor` coordinator for Scout's `⌘Space`/`⌥Space` bindings and Spotlight `"64"` ownership.
@MainActor
public final class ScoutHotkeyCoordinator {
    private let registrar: any HotKeyRegistering
    private let store: any SymbolicHotKeyStoring
    private let preferences: any HotkeyPreferencesStoring
    private var lastRegistration: HotKeyRegistrationResult?
    public private(set) var state: HotkeyCoordinatorState
    public var onStateChanged: ((HotkeyCoordinatorState) -> Void)?

    public init(registrar: any HotKeyRegistering, store: any SymbolicHotKeyStoring, preferences: any HotkeyPreferencesStoring) {
        self.registrar = registrar; self.store = store; self.preferences = preferences
        self.state = HotkeyCoordinatorState(
            preference: preferences.cmdSpacePreference, spotlightState: .enabledCmdSpace,
            ownsSpotlightDisable: preferences.spotlightOwnership?.didScoutDisableSpotlight == true,
            isPrimaryRegistered: false, isFallbackRegistered: false, lastError: nil
        )
    }

    @discardableResult public func start() -> HotkeyCoordinatorState {
        reconcile(allowTakeover: preferences.cmdSpacePreference == .explicitlyEnabled)
    }
    @discardableResult public func refreshState() -> HotkeyCoordinatorState { reconcile(allowTakeover: false) }

    @discardableResult
    public func enableCmdSpace() -> HotkeyCoordinatorState {
        let priorPreference = preferences.cmdSpacePreference
        preferences.cmdSpacePreference = .explicitlyEnabled
        let result = reconcile(allowTakeover: true)
        guard !result.isPrimaryRegistered else { return result }
        preferences.cmdSpacePreference = priorPreference
        return updateState(result.spotlightState, owns: result.ownsSpotlightDisable, registration: lastRegistration ?? .none, error: result.lastError)
    }

    @discardableResult
    public func disableCmdSpace() -> HotkeyCoordinatorState {
        preferences.cmdSpacePreference = .explicitlyDisabled
        let registration = registerIfNeeded(enablePrimary: false, enableFallback: true)
        let restored = restoreSpotlightIfOwned()
        return finalizeFallback(restored.state, owns: ownsSpotlight, registration: registration, error: restored.error)
    }

    @discardableResult
    public func setOptionSpaceFallback(_ enabled: Bool) -> HotkeyCoordinatorState {
        preferences.enableOptionSpaceFallback = enabled
        guard state.isPrimaryRegistered else {
            return fallbackState(state.spotlightState, owns: state.ownsSpotlightDisable, error: state.lastError)
        }
        let result = register(enablePrimary: true, enableFallback: enabled)
        if result.isPrimaryRegistered {
            return updateState(state.spotlightState, owns: state.ownsSpotlightDisable, registration: result, error: state.lastError)
        }
        return fallbackState(state.spotlightState, owns: state.ownsSpotlightDisable, error: errorMessage(result))
    }

    public func handleTerminate() {
        registrar.unregisterAll()
        lastRegistration = nil
        if preferences.restoreSpotlightOnQuit { _ = restoreSpotlightIfOwned() }
        updateState(state.spotlightState, owns: ownsSpotlight, registration: .none, error: nil)
    }

    private var ownsSpotlight: Bool {
        preferences.spotlightOwnership?.didScoutDisableSpotlight == true
    }

    private func reconcile(allowTakeover: Bool) -> HotkeyCoordinatorState {
        let live = readLiveState()
        if let readError = live.error {
            return fallbackState(live.state, owns: ownsSpotlight, error: readError)
        }
        let owns = reconcileOwnership(liveEntry: live.entry)
        switch preferences.cmdSpacePreference {
        case .explicitlyDisabled:
            return fallbackState(live.state, owns: owns, error: nil)
        case .automatic:
            return live.state.isAvailableForScout
                ? bindPrimaryDirectly(live.state, owns: owns)
                : fallbackState(live.state, owns: owns, error: nil)
        case .explicitlyEnabled:
            if live.state.isAvailableForScout {
                return bindPrimaryDirectly(live.state, owns: owns)
            }
            return allowTakeover
                ? attemptTakeover(liveEntry: live.entry, spotlightState: live.state)
                : fallbackState(live.state, owns: owns, error: nil)
        }
    }

    private func bindPrimaryDirectly(_ spotlightState: SpotlightHotKeyState, owns: Bool) -> HotkeyCoordinatorState {
        let result = registerIfNeeded(enablePrimary: true, enableFallback: preferences.enableOptionSpaceFallback)
        if result.isPrimaryRegistered {
            return updateState(spotlightState, owns: owns, registration: result, error: nil)
        }
        return fallbackState(spotlightState, owns: owns, error: errorMessage(result))
    }

    private func attemptTakeover(liveEntry: [String: Any]?, spotlightState: SpotlightHotKeyState) -> HotkeyCoordinatorState {
        let priorData: Data?
        if let liveEntry {
            do { priorData = try SpotlightHotKeyPlist.encodeEntry(liveEntry) } catch {
                return fallbackState(spotlightState, owns: false, error: "Failed to snapshot Spotlight hotkey: \(error.localizedDescription)")
            }
        } else {
            priorData = nil
        }

        preferences.spotlightOwnership = SpotlightOwnershipRecord(didScoutDisableSpotlight: true, priorEntryData: priorData)
        do { try store.disableSpotlightCmdSpace() } catch {
            let live = readLiveState()
            let landed = live.error != nil || live.entry.map(SpotlightHotKeyPlist.isScoutDisabledEntry) == true
            if !landed { preferences.spotlightOwnership = nil }
            return fallbackState(live.error == nil ? live.state : spotlightState, owns: landed, error: error.localizedDescription)
        }

        let result = register(enablePrimary: true, enableFallback: preferences.enableOptionSpaceFallback)
        if result.isPrimaryRegistered {
            return updateState(.disabled, owns: true, registration: result, error: nil)
        }

        var rolledBack = false
        var rollbackError: String?
        var restoredState: SpotlightHotKeyState = .disabled
        do {
            try store.restoreSpotlightEntry(liveEntry)
            preferences.spotlightOwnership = nil
            restoredState = SpotlightHotKeyPlist.classify(spotlightEntry: liveEntry)
            rolledBack = true
        } catch {
            rollbackError = error.localizedDescription
        }
        var message = errorMessage(result, rolledBack: rolledBack)
        if let rollbackError { message += " \(rollbackError)" }
        return fallbackState(restoredState, owns: ownsSpotlight, error: message)
    }

    private func restoreSpotlightIfOwned() -> (state: SpotlightHotKeyState, error: String?) {
        let live = readLiveState()
        if let readError = live.error { return (live.state, readError) }
        guard reconcileOwnership(liveEntry: live.entry), let ownership = preferences.spotlightOwnership else {
            return (live.state, nil)
        }
        let priorEntry: [String: Any]?
        if let data = ownership.priorEntryData {
            do { priorEntry = try SpotlightHotKeyPlist.decodeEntry(data) } catch {
                return (live.state, "Failed to decode Spotlight backup: \(error.localizedDescription)")
            }
        } else {
            priorEntry = nil
        }
        do {
            try store.restoreSpotlightEntry(priorEntry)
            preferences.spotlightOwnership = nil
            return (SpotlightHotKeyPlist.classify(spotlightEntry: priorEntry), nil)
        } catch {
            return (live.state, error.localizedDescription)
        }
    }

    private func readLiveState() -> (entry: [String: Any]?, state: SpotlightHotKeyState, error: String?) {
        do {
            let entry = try store.currentSpotlightEntry()
            return (entry, SpotlightHotKeyPlist.classify(spotlightEntry: entry), nil)
        } catch {
            return (nil, .enabledCmdSpace, error.localizedDescription)
        }
    }

    private func reconcileOwnership(liveEntry: [String: Any]?) -> Bool {
        guard ownsSpotlight else { return false }
        if let liveEntry, SpotlightHotKeyPlist.isScoutDisabledEntry(liveEntry) { return true }
        // Spotlight was externally re-enabled, rebound, or removed — drop ownership without writing.
        preferences.spotlightOwnership = nil
        if preferences.cmdSpacePreference == .explicitlyEnabled {
            preferences.cmdSpacePreference = .automatic
        }
        return false
    }

    private func register(enablePrimary: Bool, enableFallback: Bool) -> HotKeyRegistrationResult {
        let result = registrar.register(enablePrimary: enablePrimary, enableFallback: enableFallback)
        lastRegistration = result
        return result
    }

    private func registerIfNeeded(enablePrimary: Bool, enableFallback: Bool) -> HotKeyRegistrationResult {
        if let lastRegistration,
           lastRegistration.isPrimaryRegistered == enablePrimary,
           lastRegistration.isFallbackRegistered == enableFallback
        {
            return lastRegistration
        }
        return register(enablePrimary: enablePrimary, enableFallback: enableFallback)
    }

    private func fallbackState(_ spotlightState: SpotlightHotKeyState, owns: Bool, error: String?) -> HotkeyCoordinatorState {
        let result = registerIfNeeded(enablePrimary: false, enableFallback: true)
        return finalizeFallback(spotlightState, owns: owns, registration: result, error: error)
    }

    private func finalizeFallback(_ spotlightState: SpotlightHotKeyState, owns: Bool, registration: HotKeyRegistrationResult, error: String?) -> HotkeyCoordinatorState {
        let message: String? = registration.isFallbackRegistered ? error : {
            let fallbackError = "Could not register ⌥ + Space (status \(registration.fallbackStatus))."
            return error.map { "\($0) \(fallbackError)" } ?? fallbackError
        }()
        return updateState(spotlightState, owns: owns, registration: registration, error: message)
    }

    private func errorMessage(_ result: HotKeyRegistrationResult, rolledBack: Bool? = nil) -> String {
        let base = result.primaryConflicted ? "⌘ + Space is already in use by another app." : "Could not register ⌘ + Space (status \(result.primaryStatus))."
        guard let rolledBack else { return base }
        return rolledBack ? "\(base) Spotlight was restored." : "\(base) Spotlight rollback failed:"
    }

    @discardableResult
    private func updateState(_ spotlightState: SpotlightHotKeyState, owns: Bool, registration: HotKeyRegistrationResult, error: String?) -> HotkeyCoordinatorState {
        let updated = HotkeyCoordinatorState(
            preference: preferences.cmdSpacePreference, spotlightState: spotlightState, ownsSpotlightDisable: owns,
            isPrimaryRegistered: registration.isPrimaryRegistered, isFallbackRegistered: registration.isFallbackRegistered, lastError: error
        )
        state = updated; onStateChanged?(updated); return updated
    }
}
