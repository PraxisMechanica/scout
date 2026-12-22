import AppKit
import CoreFoundation
import Foundation

/// State of macOS Spotlight's global symbolic hotkey (ID `64`).
public enum SpotlightShortcutState: Sendable, Equatable {
    /// Key `"64"` is absent (macOS default) or enabled and bound to `⌘ + Space`.
    case spotlightOwnsCmdSpace
    /// Key `"64"` is enabled and bound to `⌥ + Space` (`modifierFlags == 524288`).
    case spotlightOnOptionSpace
    /// Key `"64"` is disabled or rebound to another non-`⌘Space`/non-`⌥Space` key.
    case availableForScout
}

/// Errors thrown when updating or reloading macOS symbolic hotkey preferences.
public enum SpotlightHotkeyError: LocalizedError, Sendable, Equatable {
    case invalidPreferencesFormat
    case preferenceSyncFailed
    case processLaunchFailed(message: String)
    case activateSettingsFailed(exitCode: Int32, stderr: String)

    public var errorDescription: String? {
        switch self {
        case .invalidPreferencesFormat:
            return "Unable to read com.apple.symbolichotkeys preferences as a valid dictionary."
        case .preferenceSyncFailed:
            return "Failed to synchronize com.apple.symbolichotkeys preferences."
        case let .processLaunchFailed(message):
            return "Failed to launch activateSettings: \(message)"
        case let .activateSettingsFailed(exitCode, stderr):
            let trimmed = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return "activateSettings exited with status \(exitCode)."
            }
            return "activateSettings exited with status \(exitCode): \(trimmed)"
        }
    }
}

/// Reads and updates macOS Spotlight's symbolic hotkey preference (`"64"`) and
/// provides helpers for opening relevant System Settings panes.
public enum SpotlightHotkeyHelper: Sendable {
    private static let domain = "com.apple.symbolichotkeys"
    private static let symbolicHotKeysKey = "AppleSymbolicHotKeys"
    private static let spotlightHotKeyID = "64"

    private static let spaceASCII = 32
    private static let spaceKeyCode = 49
    private static let optionModifierRaw = 524_288
    private static let commandModifierRaw = 1_048_576
    private static let standardType = "standard"

    private static let relevantModifiers: NSEvent.ModifierFlags = [
        .shift,
        .control,
        .option,
        .command,
    ]

    private static let activateSettingsPath =
        "/System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings"

    private static let keyboardShortcutsURLString =
        "x-apple.systempreferences:com.apple.Keyboard-Settings.extension"
    private static let fullDiskAccessURLString =
        "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"

    /// Inspects `com.apple.symbolichotkeys` (via `UserDefaults` with a direct plist fallback)
    /// to determine whether Spotlight currently owns `⌘ + Space`.
    public static func currentState() -> SpotlightShortcutState {
        guard let hotKeys = loadSymbolicHotKeys(),
              let entry = hotKeys[spotlightHotKeyID] as? [String: Any]
        else {
            return .spotlightOwnsCmdSpace
        }

        let isEnabled = boolValue(entry["enabled"]) ?? true
        guard isEnabled else {
            return .availableForScout
        }

        guard let value = entry["value"] as? [String: Any],
              let rawParameters = value["parameters"] as? [Any],
              rawParameters.count >= 3,
              let keyCode = intValue(rawParameters[1]),
              let modifierFlags = intValue(rawParameters[2])
        else {
            return .spotlightOwnsCmdSpace
        }

        guard keyCode == spaceKeyCode, modifierFlags >= 0 else {
            return .availableForScout
        }

        let modifiers = NSEvent.ModifierFlags(rawValue: UInt(modifierFlags))
            .intersection(relevantModifiers)
        if modifiers == .command {
            return .spotlightOwnsCmdSpace
        }
        if modifiers == .option {
            return .spotlightOnOptionSpace
        }
        return .availableForScout
    }

    /// Rebinds Spotlight's symbolic hotkey (`"64"`) to `⌥ + Space` so Spotlight remains
    /// usable while freeing `⌘ + Space` for Scout, and reloads symbolic hotkeys.
    ///
    /// Call only in response to an explicit user action.
    public static func swapSpotlightToOptionSpace() throws {
        var hotKeys = try loadSymbolicHotKeysForMutation()
        hotKeys[spotlightHotKeyID] = spotlightEntry(enabled: true, modifierRaw: optionModifierRaw)
        try writeAndReload(symbolicHotKeys: hotKeys)
    }

    /// Disables Spotlight's `⌘ + Space` symbolic hotkey (`"64"`) and reloads symbolic hotkeys.
    ///
    /// Call only in response to an explicit user action.
    public static func disableSpotlightCmdSpace() throws {
        var hotKeys = try loadSymbolicHotKeysForMutation()
        hotKeys[spotlightHotKeyID] = spotlightEntry(enabled: false, modifierRaw: commandModifierRaw)
        try writeAndReload(symbolicHotKeys: hotKeys)
    }

    /// Explicitly restores Spotlight's symbolic hotkey (`"64"`) to `⌘ + Space` (`enabled = true`,
    /// `parameters = (32, 49, 1048576)`) and reloads symbolic hotkeys.
    public static func restoreSpotlightCmdSpace() throws {
        var hotKeys = try loadSymbolicHotKeysForMutation()
        hotKeys[spotlightHotKeyID] = spotlightEntry(enabled: true, modifierRaw: commandModifierRaw)
        try writeAndReload(symbolicHotKeys: hotKeys)
    }

    /// Rebinds Spotlight's symbolic hotkey (`"64"`) to `⌥ + Space` and reloads symbolic hotkeys
    /// off the main actor.
    ///
    /// Call only in response to an explicit user action.
    public static func swapSpotlightToOptionSpaceAsync() async throws {
        try await Task.detached(priority: .userInitiated) {
            try swapSpotlightToOptionSpace()
        }.value
    }

    /// Disables Spotlight's `⌘ + Space` symbolic hotkey (`"64"`) and reloads symbolic hotkeys
    /// off the main actor.
    ///
    /// Call only in response to an explicit user action.
    public static func disableSpotlightCmdSpaceAsync() async throws {
        try await Task.detached(priority: .userInitiated) {
            try disableSpotlightCmdSpace()
        }.value
    }

    /// Explicitly restores Spotlight's symbolic hotkey (`"64"`) to `⌘ + Space` and reloads
    /// symbolic hotkeys off the main actor.
    public static func restoreSpotlightCmdSpaceAsync() async throws {
        try await Task.detached(priority: .userInitiated) {
            try restoreSpotlightCmdSpace()
        }.value
    }

    /// Opens macOS System Settings to Keyboard Shortcuts.
    public static func openKeyboardShortcutsSettings() {
        openSettingsURL(keyboardShortcutsURLString)
    }

    /// Opens macOS System Settings to Privacy & Security → Full Disk Access.
    public static func openFullDiskAccessSettings() {
        openSettingsURL(fullDiskAccessURLString)
    }

    // MARK: - Private helpers

    private static var preferencesFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences/\(domain).plist")
    }

    private static func spotlightValue(modifierRaw: Int) -> [String: Any] {
        [
            "parameters": [spaceASCII, spaceKeyCode, modifierRaw],
            "type": standardType,
        ]
    }

    private static func spotlightEntry(enabled: Bool, modifierRaw: Int) -> [String: Any] {
        [
            "enabled": enabled,
            "value": spotlightValue(modifierRaw: modifierRaw),
        ]
    }

    private static func loadSymbolicHotKeys() -> [String: Any]? {
        if let defaultsDict = UserDefaults(suiteName: domain)?.dictionary(forKey: symbolicHotKeysKey),
           defaultsDict[spotlightHotKeyID] != nil
        {
            return defaultsDict
        }

        if let plistDict = readPlistRootDictionary(),
           let hotKeys = plistDict[symbolicHotKeysKey] as? [String: Any]
        {
            return hotKeys
        }

        return UserDefaults(suiteName: domain)?.dictionary(forKey: symbolicHotKeysKey)
    }

    private static func loadSymbolicHotKeysForMutation() throws -> [String: Any] {
        let domainCF = domain as CFString
        let keyCF = symbolicHotKeysKey as CFString

        if let rawValue = CFPreferencesCopyValue(
            keyCF,
            domainCF,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        ) {
            guard let hotKeys = rawValue as? [String: Any] else {
                throw SpotlightHotkeyError.invalidPreferencesFormat
            }
            return hotKeys
        }

        if let plistRoot = readPlistRootDictionary() {
            guard let existing = plistRoot[symbolicHotKeysKey] else {
                return [:]
            }
            guard let hotKeys = existing as? [String: Any] else {
                throw SpotlightHotkeyError.invalidPreferencesFormat
            }
            return hotKeys
        }

        if let defaultsDict = UserDefaults(suiteName: domain)?.dictionary(forKey: symbolicHotKeysKey) {
            return defaultsDict
        }

        return [:]
    }

    private static func readPlistRootDictionary() -> [String: Any]? {
        let url = preferencesFileURL
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(
                  from: data,
                  options: [],
                  format: nil
              )
        else {
            return nil
        }
        return plist as? [String: Any]
    }

    private static func writeAndReload(symbolicHotKeys: [String: Any]) throws {
        let domainCF = domain as CFString
        let keyCF = symbolicHotKeysKey as CFString

        CFPreferencesSetValue(
            keyCF,
            symbolicHotKeys as CFDictionary,
            domainCF,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )

        guard CFPreferencesSynchronize(
            domainCF,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        ) else {
            throw SpotlightHotkeyError.preferenceSyncFailed
        }

        try runActivateSettings()
    }

    private static func runActivateSettings() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: activateSettingsPath)
        process.arguments = ["-u"]

        let stderrPipe = Pipe()
        process.standardError = stderrPipe
        process.standardOutput = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            throw SpotlightHotkeyError.processLaunchFailed(message: error.localizedDescription)
        }

        let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            let stderrText = String(data: stderrData, encoding: .utf8) ?? ""
            throw SpotlightHotkeyError.activateSettingsFailed(
                exitCode: process.terminationStatus,
                stderr: stderrText
            )
        }
    }

    private static func openSettingsURL(_ string: String) {
        guard let url = URL(string: string) else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    private static func boolValue(_ value: Any?) -> Bool? {
        if let bool = value as? Bool {
            return bool
        }
        if let number = value as? NSNumber {
            return number.boolValue
        }
        return nil
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let int = value as? Int {
            return int
        }
        if let number = value as? NSNumber {
            return number.intValue
        }
        return nil
    }
}
