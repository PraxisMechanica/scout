import AppKit
import CoreFoundation
import Foundation
import ScoutCore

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

/// Thin macOS `SymbolicHotKeyStoring` adapter backed by `com.apple.symbolichotkeys`.
@MainActor
public final class SpotlightHotkeyStore: SymbolicHotKeyStoring {
    public init() {}

    public func currentSpotlightEntry() throws -> [String: Any]? {
        try SpotlightHotkeyHelper.currentSpotlightEntry()
    }

    public func disableSpotlightCmdSpace() throws {
        try SpotlightHotkeyHelper.disableSpotlightCmdSpace()
    }

    public func restoreSpotlightEntry(_ entry: [String: Any]?) throws {
        try SpotlightHotkeyHelper.restoreSpotlightEntry(entry)
    }
}

/// Reads and updates macOS Spotlight's symbolic hotkey preference (`"64"`) and
/// opens relevant System Settings panes.
public enum SpotlightHotkeyHelper: Sendable {
    private static let activateSettingsPath =
        "/System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings"
    private static let keyboardShortcutsURLString =
        "x-apple.systempreferences:com.apple.Keyboard-Settings.extension"
    private static let fullDiskAccessURLString =
        "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"

    /// Reads the raw key `"64"` dictionary from `AppleSymbolicHotKeys`, or `nil` if absent.
    public static func currentSpotlightEntry() throws -> [String: Any]? {
        let hotKeys = try loadSymbolicHotKeys()
        do { return try SpotlightHotKeyPlist.extractSpotlightEntry(from: hotKeys) }
        catch { throw SpotlightHotkeyError.invalidPreferencesFormat }
    }

    /// Disables Spotlight's `⌘ + Space` symbolic hotkey (`"64"`) and reloads symbolic hotkeys.
    public static func disableSpotlightCmdSpace() throws {
        var hotKeys = try loadSymbolicHotKeys()
        hotKeys[SpotlightHotKeyConstants.spotlightHotKeyID] = SpotlightHotKeyPlist.defaultSpotlightEntry(enabled: false)
        try writeAndReload(symbolicHotKeys: hotKeys)
    }

    /// Restores Spotlight's key `"64"` to an exact prior dictionary, or removes key `"64"` if `nil`.
    public static func restoreSpotlightEntry(_ entry: [String: Any]?) throws {
        var hotKeys = try loadSymbolicHotKeys()
        if let entry {
            hotKeys[SpotlightHotKeyConstants.spotlightHotKeyID] = entry
        } else {
            hotKeys.removeValue(forKey: SpotlightHotKeyConstants.spotlightHotKeyID)
        }
        try writeAndReload(symbolicHotKeys: hotKeys)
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
            .appendingPathComponent("Library/Preferences/\(SpotlightHotKeyConstants.domain).plist")
    }

    private static func loadSymbolicHotKeys() throws -> [String: Any] {
        let domainCF = SpotlightHotKeyConstants.domain as CFString
        let keyCF = SpotlightHotKeyConstants.symbolicHotKeysKey as CFString

        if let rawValue = CFPreferencesCopyValue(
            keyCF, domainCF, kCFPreferencesCurrentUser, kCFPreferencesAnyHost
        ) {
            guard let hotKeys = rawValue as? [String: Any] else {
                throw SpotlightHotkeyError.invalidPreferencesFormat
            }
            return hotKeys
        }

        if let plistRoot = readPlistRootDictionary() {
            guard let existing = plistRoot[SpotlightHotKeyConstants.symbolicHotKeysKey] else { return [:] }
            guard let hotKeys = existing as? [String: Any] else {
                throw SpotlightHotkeyError.invalidPreferencesFormat
            }
            return hotKeys
        }

        return UserDefaults(suiteName: SpotlightHotKeyConstants.domain)?
            .dictionary(forKey: SpotlightHotKeyConstants.symbolicHotKeysKey) ?? [:]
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
        let domainCF = SpotlightHotKeyConstants.domain as CFString
        let keyCF = SpotlightHotKeyConstants.symbolicHotKeysKey as CFString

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
}
