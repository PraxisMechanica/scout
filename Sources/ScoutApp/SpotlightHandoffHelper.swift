import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ScoutCore

enum SpotlightHandoffResult: Sendable, Equatable {
    case openedRealSpotlight
    case needsAccessibilityPermission
    case spotlightTriggerUnavailable
}

struct SpotlightShortcutDescriptor: Sendable, Equatable {
    let keyCode: CGKeyCode
    let eventFlags: CGEventFlags

    /// Extracts a non-`⌘Space` enabled Spotlight shortcut from `com.apple.symbolichotkeys` key `"64"`.
    static func extract(from entry: [String: Any]?) -> SpotlightShortcutDescriptor? {
        guard SpotlightHotKeyPlist.classify(spotlightEntry: entry) == .rebound,
              let entry,
              let value = entry["value"] as? [String: Any],
              let params = value["parameters"] as? [Any],
              params.count >= 3,
              let rawKeyCode = intValue(params[1]),
              let rawMods = intValue(params[2]),
              rawKeyCode >= 0,
              rawKeyCode <= 127,
              rawMods >= 0
        else {
            return nil
        }

        let flags = cgEventFlags(from: rawMods)
        if rawKeyCode == SpotlightHotKeyConstants.spaceKeyCode && flags.isEmpty {
            return nil
        }

        return SpotlightShortcutDescriptor(
            keyCode: CGKeyCode(rawKeyCode),
            eventFlags: flags
        )
    }

    static func cgEventFlags(from rawModifiers: Int) -> CGEventFlags {
        var flags: CGEventFlags = []
        if (rawModifiers & (1 << 17)) != 0 { flags.insert(.maskShift) }
        if (rawModifiers & (1 << 18)) != 0 { flags.insert(.maskControl) }
        if (rawModifiers & (1 << 19)) != 0 { flags.insert(.maskAlternate) }
        if (rawModifiers & SpotlightHotKeyConstants.commandModifierRaw) != 0 { flags.insert(.maskCommand) }
        return flags
    }

    private static func intValue(_ value: Any?) -> Int? {
        (value as? Int) ?? (value as? NSNumber)?.intValue
    }
}

enum SpotlightMenuBarMatcher {
    private static let exactNames: Set<String> = [
        "spotlight",
        "spotlightsearch",
        "spotlight search",
        "com.apple.menuextra.spotlight",
        "com.apple.spotlight",
        "menuextra-spotlight",
        "item-spotlight",
    ]

    static func isSpotlightMenuBarItem(
        identifier: String?,
        subrole: String?,
        description: String?,
        title: String?
    ) -> Bool {
        if let id = normalized(identifier), id.contains("spotlight") {
            return true
        }
        for raw in [subrole, description, title] {
            guard let text = normalized(raw) else { continue }
            if exactNames.contains(text) || text.hasPrefix("spotlight ") {
                return true
            }
        }
        return false
    }

    private static func normalized(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed.lowercased()
    }
}

enum SpotlightWindowMatcher {
    static func isSpotlightPanelWindow(_ info: [String: Any]) -> Bool {
        guard (info[kCGWindowOwnerName as String] as? String) == "Spotlight",
              let bounds = info[kCGWindowBounds as String] as? [String: Any],
              let width = doubleValue(bounds["Width"]),
              let height = doubleValue(bounds["Height"])
        else {
            return false
        }
        // Skip the thin menu bar icon window (~24–38pt tall).
        return width > 120 && height > 40
    }

    private static func doubleValue(_ value: Any?) -> Double? {
        (value as? Double) ?? (value as? NSNumber)?.doubleValue
    }
}

@MainActor
protocol SpotlightHandoffPerforming {
    var isAccessibilityTrusted: Bool { get }
    func openRealSpotlight(query: String, beforeShow: () -> Void) -> SpotlightHandoffResult
    func openAccessibilitySettings()
    func openMenuBarSettings()
    func openFinderSpotlight(query: String)
}

/// Switches directly to the native macOS Spotlight HUD using pure Swift
/// Accessibility (`AXUIElement`) and `CoreGraphics` (`CGEvent`) APIs.
@MainActor
final class MacOSSpotlightHandoff: SpotlightHandoffPerforming {
    static let spotlightAppPath = "/System/Library/CoreServices/Spotlight.app"
    static let accessibilitySettingsURL = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
    static let menuBarSettingsURL = "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension"

    private static let hostBundleIDs = [
        "com.apple.Spotlight",
        "com.apple.controlcenter",
        "com.apple.systemuiserver",
    ]
    nonisolated private static let pasteVirtualKey: CGKeyCode = 9 // 'v'
    nonisolated private static let maxSearchDepth = 3
    nonisolated private static let windowPollInterval: TimeInterval = 0.025
    nonisolated private static let maxWindowPollAttempts = 14 // ~350 ms
    nonisolated private static let focusSettleDelay: TimeInterval = 0.04

    var isAccessibilityTrusted: Bool {
        AXIsProcessTrusted()
    }

    func openRealSpotlight(query: String, beforeShow: () -> Void) -> SpotlightHandoffResult {
        guard AXIsProcessTrusted() else {
            return .needsAccessibilityPermission
        }

        let menuBarItem = findSpotlightMenuBarItem()
        let fallbackShortcut = SpotlightShortcutDescriptor.extract(
            from: try? SpotlightHotkeyHelper.currentSpotlightEntry()
        )
        guard menuBarItem != nil || fallbackShortcut != nil else {
            return .spotlightTriggerUnavailable
        }

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(trimmed, forType: .string)
        }

        beforeShow()

        var triggered = false
        if let menuBarItem {
            triggered = AXUIElementPerformAction(menuBarItem, kAXPressAction as CFString) == .success
        }
        if !triggered, let fallbackShortcut {
            triggered = Self.postKeyChord(keyCode: fallbackShortcut.keyCode, flags: fallbackShortcut.eventFlags)
        }
        guard triggered else {
            return .spotlightTriggerUnavailable
        }

        if !trimmed.isEmpty {
            scheduleQueryPaste()
        }
        return .openedRealSpotlight
    }

    func openAccessibilitySettings() {
        // Matches kAXTrustedCheckOptionPrompt without referencing the non-Sendable C global.
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        if let url = URL(string: Self.accessibilitySettingsURL) {
            NSWorkspace.shared.open(url)
        }
    }

    func openMenuBarSettings() {
        if let url = URL(string: Self.menuBarSettingsURL) {
            NSWorkspace.shared.open(url)
        }
    }

    func openFinderSpotlight(query: String) {
        NSWorkspace.shared.showSearchResults(forQueryString: query)
    }

    // MARK: - Private helpers

    private func findSpotlightMenuBarItem() -> AXUIElement? {
        for bundleID in Self.hostBundleIDs {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID) {
                let appElement = AXUIElementCreateApplication(app.processIdentifier)
                for attr in [kAXExtrasMenuBarAttribute, kAXMenuBarAttribute] {
                    guard let bar = copyElement(appElement, attribute: attr as CFString),
                          let match = searchChildren(of: bar, depth: 0)
                    else {
                        continue
                    }
                    return match
                }
            }
        }
        return nil
    }

    private func searchChildren(of element: AXUIElement, depth: Int) -> AXUIElement? {
        guard depth <= Self.maxSearchDepth else { return nil }
        var rawChildren: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &rawChildren) == .success,
              let children = rawChildren as? [AXUIElement]
        else {
            return nil
        }

        for child in children {
            let role = copyString(child, attribute: kAXRoleAttribute as CFString)
            if role == (kAXMenuBarItemRole as String) {
                let identifier = copyString(child, attribute: kAXIdentifierAttribute as CFString)
                let subrole = copyString(child, attribute: kAXSubroleAttribute as CFString)
                let description = copyString(child, attribute: kAXDescriptionAttribute as CFString)
                let title = copyString(child, attribute: kAXTitleAttribute as CFString)
                if SpotlightMenuBarMatcher.isSpotlightMenuBarItem(
                    identifier: identifier,
                    subrole: subrole,
                    description: description,
                    title: title
                ) {
                    return child
                }
            }
            if let nested = searchChildren(of: child, depth: depth + 1) {
                return nested
            }
        }
        return nil
    }

    private func copyElement(_ element: AXUIElement, attribute: CFString) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success,
              let value,
              CFGetTypeID(value) == AXUIElementGetTypeID()
        else {
            return nil
        }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    private func copyString(_ element: AXUIElement, attribute: CFString) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else {
            return nil
        }
        return value as? String
    }

    private func scheduleQueryPaste() {
        DispatchQueue.global(qos: .userInitiated).async {
            var windowVisible = false
            for _ in 0..<Self.maxWindowPollAttempts {
                if Self.isSpotlightPanelOnScreen() {
                    windowVisible = true
                    break
                }
                Thread.sleep(forTimeInterval: Self.windowPollInterval)
            }
            guard windowVisible, AXIsProcessTrusted() else {
                return
            }
            Thread.sleep(forTimeInterval: Self.focusSettleDelay)
            _ = Self.postKeyChord(keyCode: Self.pasteVirtualKey, flags: .maskCommand)
        }
    }

    nonisolated private static func isSpotlightPanelOnScreen() -> Bool {
        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return false
        }
        return list.contains(where: SpotlightWindowMatcher.isSpotlightPanelWindow)
    }

    @discardableResult
    nonisolated private static func postKeyChord(keyCode: CGKeyCode, flags: CGEventFlags) -> Bool {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        else {
            return false
        }
        keyDown.flags = flags
        keyUp.flags = flags
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
        return true
    }
}
