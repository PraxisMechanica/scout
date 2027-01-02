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

    static func menuBarCenter(position: CGPoint, size: CGSize) -> CGPoint? {
        guard position.x.isFinite,
              position.y.isFinite,
              size.width.isFinite,
              size.height.isFinite,
              size.width > 0,
              size.height > 0
        else {
            return nil
        }
        return CGPoint(x: position.x + size.width / 2, y: position.y + size.height / 2)
    }

    private static func normalized(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed.lowercased()
    }
}

enum SpotlightQueryTransfer {
    /// Sets Spotlight's query directly via Accessibility `AXValue`, falling back to paste only on failure.
    /// Returns `true` when `AXValue` succeeded and the clipboard was left untouched.
    @discardableResult
    static func transfer(
        _ query: String,
        setAXValue: (String) -> Bool,
        pasteFallback: (String) -> Void
    ) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if setAXValue(trimmed) {
            return true
        }
        pasteFallback(trimmed)
        return false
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
    func requestAccessibilityAccess()
    func openFinderSpotlight(query: String)
}

/// Switches directly to the native macOS Spotlight HUD using pure Swift
/// Accessibility (`AXUIElement`) and `CoreGraphics` (`CGEvent`) APIs.
@MainActor
final class MacOSSpotlightHandoff: SpotlightHandoffPerforming {
    static let accessibilitySettingsURL = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"

    private static let hostBundleIDs = ["com.apple.Spotlight", "com.apple.controlcenter", "com.apple.systemuiserver"]
    nonisolated private static let spotlightBundleID = "com.apple.Spotlight"
    nonisolated private static let pasteVirtualKey: CGKeyCode = 9 // 'v'
    nonisolated private static let maxMenuBarSearchDepth = 3
    nonisolated private static let maxWindowSearchDepth = 8
    nonisolated private static let hideSettleDelay: TimeInterval = 0.03
    nonisolated private static let clickHoldDelay: TimeInterval = 0.03
    nonisolated private static let cursorRestoreDelay: TimeInterval = 0.01
    nonisolated private static let windowPollInterval: TimeInterval = 0.02
    nonisolated private static let maxWindowPollAttempts = 25 // ~500 ms
    nonisolated private static let focusSettleDelay: TimeInterval = 0.025

    var isAccessibilityTrusted: Bool { AXIsProcessTrusted() }

    func openRealSpotlight(query: String, beforeShow: () -> Void) -> SpotlightHandoffResult {
        guard AXIsProcessTrusted() else { return .needsAccessibilityPermission }
        let menuBarCenter = findSpotlightMenuBarCenter()
        let fallbackShortcut = SpotlightShortcutDescriptor.extract(from: try? SpotlightHotkeyHelper.currentSpotlightEntry())
        guard menuBarCenter != nil || fallbackShortcut != nil else { return .spotlightTriggerUnavailable }

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        beforeShow()

        DispatchQueue.global(qos: .userInitiated).async {
            // Let AppKit finish ordering out Scout's panel before firing the trigger.
            Thread.sleep(forTimeInterval: Self.hideSettleDelay)
            guard AXIsProcessTrusted() else { return }

            if !Self.isSpotlightPanelOnScreen() {
                var triggered = menuBarCenter.map(Self.clickMenuBarPointAndRestoreCursor) ?? false
                if !triggered, let fallbackShortcut {
                    triggered = Self.postKeyChord(keyCode: fallbackShortcut.keyCode, flags: fallbackShortcut.eventFlags)
                }
                guard triggered else { return }
            }
            if !trimmed.isEmpty { Self.applyQueryWhenReady(trimmed) }
        }
        return .openedRealSpotlight
    }

    func requestAccessibilityAccess() {
        // Matches kAXTrustedCheckOptionPrompt without referencing the non-Sendable C global.
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        if let url = URL(string: Self.accessibilitySettingsURL) { NSWorkspace.shared.open(url) }
    }

    func openFinderSpotlight(query: String) {
        NSWorkspace.shared.showSearchResults(forQueryString: query)
    }

    // MARK: - Private helpers

    private func findSpotlightMenuBarCenter() -> CGPoint? {
        for bundleID in Self.hostBundleIDs {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID) {
                let appElement = AXUIElementCreateApplication(app.processIdentifier)
                for attr in [kAXExtrasMenuBarAttribute, kAXMenuBarAttribute] {
                    if let bar = Self.copyElement(appElement, attribute: attr as CFString),
                       let center = searchMenuBarCenter(of: bar, depth: 0) {
                        return center
                    }
                }
            }
        }
        return nil
    }

    private func searchMenuBarCenter(of element: AXUIElement, depth: Int) -> CGPoint? {
        guard depth <= Self.maxMenuBarSearchDepth else { return nil }
        for child in Self.copyElementArray(element, attribute: kAXChildrenAttribute as CFString) {
            if Self.copyString(child, attribute: kAXRoleAttribute as CFString) == (kAXMenuBarItemRole as String),
               SpotlightMenuBarMatcher.isSpotlightMenuBarItem(
                   identifier: Self.copyString(child, attribute: kAXIdentifierAttribute as CFString),
                   subrole: Self.copyString(child, attribute: kAXSubroleAttribute as CFString),
                   description: Self.copyString(child, attribute: kAXDescriptionAttribute as CFString),
                   title: Self.copyString(child, attribute: kAXTitleAttribute as CFString)
               ),
               let frame = Self.copyAXFrame(child),
               let center = SpotlightMenuBarMatcher.menuBarCenter(position: frame.position, size: frame.size) {
                return center
            }
            if let nested = searchMenuBarCenter(of: child, depth: depth + 1) { return nested }
        }
        return nil
    }

    nonisolated private static func applyQueryWhenReady(_ trimmed: String) {
        var windowVisible = false
        var searchField: AXUIElement?
        for _ in 0..<Self.maxWindowPollAttempts {
            if let field = Self.findSpotlightSearchField() {
                searchField = field
                windowVisible = true
                break
            }
            if Self.isSpotlightPanelOnScreen() { windowVisible = true }
            Thread.sleep(forTimeInterval: Self.windowPollInterval)
        }
        guard windowVisible, AXIsProcessTrusted() else { return }

        SpotlightQueryTransfer.transfer(
            trimmed,
            setAXValue: { text in
                guard let searchField else { return false }
                return AXUIElementSetAttributeValue(searchField, kAXValueAttribute as CFString, text as CFString) == .success
            },
            pasteFallback: Self.copyAndPasteQuery
        )
    }

    nonisolated private static func findSpotlightSearchField() -> AXUIElement? {
        let spotlightPIDs = Set(
            NSRunningApplication.runningApplications(withBundleIdentifier: Self.spotlightBundleID).map(\.processIdentifier)
        )
        guard !spotlightPIDs.isEmpty else { return nil }

        if let focused = Self.copyElement(AXUIElementCreateSystemWide(), attribute: kAXFocusedUIElementAttribute as CFString) {
            var pid: pid_t = 0
            if AXUIElementGetPid(focused, &pid) == .success, spotlightPIDs.contains(pid), Self.isSearchField(focused) {
                return focused
            }
        }
        for pid in spotlightPIDs {
            for window in Self.copyElementArray(AXUIElementCreateApplication(pid), attribute: kAXWindowsAttribute as CFString) {
                if let field = Self.searchField(in: window, depth: 0) { return field }
            }
        }
        return nil
    }

    nonisolated private static func searchField(in element: AXUIElement, depth: Int) -> AXUIElement? {
        guard depth <= Self.maxWindowSearchDepth else { return nil }
        if Self.isSearchField(element) { return element }
        for child in Self.copyElementArray(element, attribute: kAXChildrenAttribute as CFString) {
            if let found = Self.searchField(in: child, depth: depth + 1) { return found }
        }
        return nil
    }

    nonisolated private static func isSearchField(_ element: AXUIElement) -> Bool {
        Self.copyString(element, attribute: kAXRoleAttribute as CFString) == (kAXTextFieldRole as String)
            || Self.copyString(element, attribute: kAXSubroleAttribute as CFString) == "AXSearchField"
            || Self.copyString(element, attribute: kAXIdentifierAttribute as CFString) == "SpotlightSearchField"
    }

    nonisolated private static func copyElement(_ element: AXUIElement, attribute: CFString) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    nonisolated private static func copyElementArray(_ element: AXUIElement, attribute: CFString) -> [AXUIElement] {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &raw) == .success else { return [] }
        return (raw as? [AXUIElement]) ?? []
    }

    nonisolated private static func copyString(_ element: AXUIElement, attribute: CFString) -> String? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute, &value) == .success ? (value as? String) : nil
    }

    nonisolated private static func copyAXFrame(_ element: AXUIElement) -> (position: CGPoint, size: CGSize)? {
        var rawPos: CFTypeRef?
        var rawSize: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &rawPos) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &rawSize) == .success,
              let rawPos, CFGetTypeID(rawPos) == AXValueGetTypeID(),
              let rawSize, CFGetTypeID(rawSize) == AXValueGetTypeID() else { return nil }
        var position = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(unsafeDowncast(rawPos, to: AXValue.self), .cgPoint, &position),
              AXValueGetValue(unsafeDowncast(rawSize, to: AXValue.self), .cgSize, &size) else { return nil }
        return (position, size)
    }

    nonisolated private static func copyAndPasteQuery(_ query: String) {
        DispatchQueue.main.sync {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(query, forType: .string)
        }
        Thread.sleep(forTimeInterval: Self.focusSettleDelay)
        _ = Self.postKeyChord(keyCode: Self.pasteVirtualKey, flags: .maskCommand)
    }

    nonisolated private static func clickMenuBarPointAndRestoreCursor(_ center: CGPoint) -> Bool {
        let savedCursor = CGEvent(source: nil)?.location
        guard let source = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(mouseEventSource: source, mouseType: .leftMouseDown, mouseCursorPosition: center, mouseButton: .left),
              let up = CGEvent(mouseEventSource: source, mouseType: .leftMouseUp, mouseCursorPosition: center, mouseButton: .left)
        else { return false }
        down.post(tap: .cghidEventTap)
        Thread.sleep(forTimeInterval: Self.clickHoldDelay)
        up.post(tap: .cghidEventTap)
        Thread.sleep(forTimeInterval: Self.cursorRestoreDelay)
        if let savedCursor {
            CGWarpMouseCursorPosition(savedCursor)
            CGAssociateMouseAndMouseCursorPosition(1)
        }
        return true
    }

    nonisolated private static func isSpotlightPanelOnScreen() -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        return list.contains(where: SpotlightWindowMatcher.isSpotlightPanelWindow)
    }

    @discardableResult
    nonisolated private static func postKeyChord(keyCode: CGKeyCode, flags: CGEventFlags) -> Bool {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        else { return false }
        keyDown.flags = flags
        keyUp.flags = flags
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
        return true
    }
}
