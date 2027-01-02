import CoreGraphics
import Foundation
import Testing
@testable import ScoutApp
@testable import ScoutCore

@MainActor private final class HandoffStubRegistrar: HotKeyRegistering {
    func register(enablePrimary: Bool, enableFallback: Bool) -> HotKeyRegistrationResult { .none }
    func unregisterAll() {}
}

@MainActor private final class HandoffStubStore: SymbolicHotKeyStoring {
    func currentSpotlightEntry() throws -> [String: Any]? { nil }
    func disableSpotlightCmdSpace() throws {}
    func restoreSpotlightEntry(_ entry: [String: Any]?) throws {}
}

@MainActor private final class HandoffStubPrefs: HotkeyPreferencesStoring {
    var cmdSpacePreference: CmdSpacePreference = .automatic
    var enableOptionSpaceFallback = true
    var restoreSpotlightOnQuit = true
    var spotlightOwnership: SpotlightOwnershipRecord?
}

@MainActor
private final class FakeSpotlightHandoff: SpotlightHandoffPerforming {
    var isAccessibilityTrusted: Bool
    var nextResult: SpotlightHandoffResult = .openedRealSpotlight
    private(set) var openCalls: [String] = []
    private(set) var accessibilitySettingsOpens = 0
    private(set) var menuBarSettingsOpens = 0
    private(set) var finderQueries: [String] = []
    private(set) var didInvokeBeforeShow = false

    init(isAccessibilityTrusted: Bool) {
        self.isAccessibilityTrusted = isAccessibilityTrusted
    }

    func openRealSpotlight(query: String, beforeShow: () -> Void) -> SpotlightHandoffResult {
        openCalls.append(query)
        guard isAccessibilityTrusted else {
            return .needsAccessibilityPermission
        }
        guard nextResult == .openedRealSpotlight else {
            return nextResult
        }
        didInvokeBeforeShow = true
        beforeShow()
        return .openedRealSpotlight
    }

    func openAccessibilitySettings() {
        accessibilitySettingsOpens += 1
    }

    func openMenuBarSettings() {
        menuBarSettingsOpens += 1
    }

    func openFinderSpotlight(query: String) {
        finderQueries.append(query)
    }
}

@Suite("Real Spotlight Handoff")
struct SpotlightHandoffTests {
    private static func makeEngine() throws -> SearchEngine {
        try SearchEngine(
            config: SearchConfig(
                roots: [],
                excludedDirectoryNames: [],
                excludedPathPrefixes: [],
                databasePath: ":memory:",
                maxDepth: 1,
                maxIndexedItems: 100,
                enableVectorSearch: false,
                enableSystemSettings: false
            )
        )
    }

    @MainActor
    private static func makeViewModel(
        tabs: [SearchTab],
        handoff: FakeSpotlightHandoff
    ) throws -> SearchViewModel {
        let engine = try makeEngine()
        return SearchViewModel(
            engine: engine,
            hotkeyCoordinator: ScoutHotkeyCoordinator(
                registrar: HandoffStubRegistrar(),
                store: HandoffStubStore(),
                preferences: HandoffStubPrefs()
            ),
            spotlightHandoff: handoff,
            availableTabsProvider: { tabs },
            openURL: { _ in true },
            revealURLs: { _ in },
            copyText: { _ in }
        )
    }

    @Test("SpotlightShortcutDescriptor extracts only enabled non-Cmd+Space shortcuts")
    func shortcutDescriptorExtraction() {
        // Default Cmd+Space and disabled entries are ignored.
        #expect(SpotlightShortcutDescriptor.extract(from: nil) == nil)
        #expect(SpotlightShortcutDescriptor.extract(from: SpotlightHotKeyPlist.defaultSpotlightEntry(enabled: true)) == nil)
        #expect(SpotlightShortcutDescriptor.extract(from: SpotlightHotKeyPlist.defaultSpotlightEntry(enabled: false)) == nil)

        // Bare Space is rejected.
        let bareSpace: [String: Any] = [
            "enabled": true,
            "value": ["parameters": [32, 49, 0], "type": "standard"],
        ]
        #expect(SpotlightShortcutDescriptor.extract(from: bareSpace) == nil)

        // Out-of-range keyCode is rejected.
        let badKeyCode: [String: Any] = [
            "enabled": true,
            "value": ["parameters": [32, 200, 1 << 19], "type": "standard"],
        ]
        #expect(SpotlightShortcutDescriptor.extract(from: badKeyCode) == nil)

        // Rebound Opt+Space extracts cleanly.
        let optSpace: [String: Any] = [
            "enabled": true,
            "value": ["parameters": [32, 49, 1 << 19], "type": "standard"],
        ]
        let optDesc = SpotlightShortcutDescriptor.extract(from: optSpace)
        #expect(optDesc == SpotlightShortcutDescriptor(keyCode: 49, eventFlags: .maskAlternate))

        // Rebound Ctrl+Shift+Cmd+S extracts exact combined flags.
        let multiMod: [String: Any] = [
            "enabled": true,
            "value": [
                "parameters": [115, 1, (1 << 17) | (1 << 18) | (1 << 20)],
                "type": "standard",
            ],
        ]
        let multiDesc = SpotlightShortcutDescriptor.extract(from: multiMod)
        #expect(multiDesc == SpotlightShortcutDescriptor(keyCode: 1, eventFlags: [.maskShift, .maskControl, .maskCommand]))
    }

    @Test("SpotlightMenuBarMatcher recognizes Spotlight items and rejects unrelated menu bar items")
    func menuBarMatcher() {
        #expect(SpotlightMenuBarMatcher.isSpotlightMenuBarItem(
            identifier: "com.apple.menuextra.spotlight", subrole: nil, description: nil, title: nil
        ))
        #expect(SpotlightMenuBarMatcher.isSpotlightMenuBarItem(
            identifier: nil, subrole: nil, description: "Spotlight", title: nil
        ))
        #expect(SpotlightMenuBarMatcher.isSpotlightMenuBarItem(
            identifier: nil, subrole: nil, description: "Spotlight search", title: nil
        ))
        #expect(SpotlightMenuBarMatcher.isSpotlightMenuBarItem(
            identifier: nil, subrole: "SpotlightSearch", description: nil, title: nil
        ))
        #expect(!SpotlightMenuBarMatcher.isSpotlightMenuBarItem(
            identifier: "com.apple.menuextra.wifi", subrole: nil, description: "Wi-Fi", title: "Wi-Fi"
        ))
        #expect(!SpotlightMenuBarMatcher.isSpotlightMenuBarItem(
            identifier: "com.example.search", subrole: nil, description: "Search", title: "Search"
        ))
    }

    @Test("SpotlightWindowMatcher accepts Spotlight panel windows and rejects menu bar icon windows")
    func windowMatcher() {
        let hudWindow: [String: Any] = [
            kCGWindowOwnerName as String: "Spotlight",
            kCGWindowBounds as String: ["Width": 680.0, "Height": 56.0],
        ]
        let menuBarIconWindow: [String: Any] = [
            kCGWindowOwnerName as String: "Spotlight",
            kCGWindowBounds as String: ["Width": 34.0, "Height": 24.0],
        ]
        let otherWindow: [String: Any] = [
            kCGWindowOwnerName as String: "Finder",
            kCGWindowBounds as String: ["Width": 800.0, "Height": 600.0],
        ]
        #expect(SpotlightWindowMatcher.isSpotlightPanelWindow(hudWindow))
        #expect(!SpotlightWindowMatcher.isSpotlightPanelWindow(menuBarIconWindow))
        #expect(!SpotlightWindowMatcher.isSpotlightPanelWindow(otherWindow))
    }

    @MainActor
    @Test("Single-other-tab cycleTab and selectTab immediately hide Scout and open real Spotlight when trusted")
    func instantSwitchWhenTwoTabsAndTrusted() throws {
        let handoff = FakeSpotlightHandoff(isAccessibilityTrusted: true)
        let vm = try Self.makeViewModel(tabs: [.scout, .spotlight], handoff: handoff)
        var hideCount = 0
        vm.onHidePanel = { hideCount += 1 }
        vm.query = "  airdrop  "

        vm.cycleTab()
        #expect(handoff.openCalls == ["airdrop"])
        #expect(handoff.didInvokeBeforeShow)
        #expect(hideCount == 1)

        vm.selectTab(.spotlight)
        #expect(handoff.openCalls == ["airdrop", "airdrop"])
        #expect(hideCount == 2)
    }

    @MainActor
    @Test("Three-tab cycleTab lands on Spotlight card so Tab reaches Raycast, and Return opens real Spotlight")
    func threeTabCycleLandsOnCardAndReturnLaunches() throws {
        let raycast = try #require(ExternalLauncher.knownMacOSLaunchers.first { $0.id == "raycast" })
        let handoff = FakeSpotlightHandoff(isAccessibilityTrusted: true)
        let vm = try Self.makeViewModel(tabs: [.scout, .spotlight, .external(raycast)], handoff: handoff)
        var hideCount = 0
        vm.onHidePanel = { hideCount += 1 }
        vm.query = "notes"

        vm.cycleTab()
        #expect(vm.activeTab == .spotlight)
        #expect(handoff.openCalls.isEmpty)
        #expect(hideCount == 0)

        // Pressing Tab again moves past Spotlight to Raycast.
        vm.cycleTab()
        #expect(vm.activeTab == .external(raycast))

        // Reverse Tab lands back on Spotlight card; Return launches real Spotlight.
        vm.cycleTab(reverse: true)
        #expect(vm.activeTab == .spotlight)
        vm.openMatch()
        #expect(handoff.openCalls == ["notes"])
        #expect(hideCount == 1)
    }

    @MainActor
    @Test("Untrusted Accessibility keeps Spotlight handoff card open and Return opens Accessibility settings")
    func untrustedShowsAccessibilityCard() throws {
        let handoff = FakeSpotlightHandoff(isAccessibilityTrusted: false)
        let vm = try Self.makeViewModel(tabs: [.scout, .spotlight], handoff: handoff)
        var hideCount = 0
        vm.onHidePanel = { hideCount += 1 }
        vm.query = "airdrop"

        vm.cycleTab()
        #expect(vm.activeTab == .spotlight)
        #expect(!vm.isSpotlightAccessibilityTrusted)
        #expect(!vm.spotlightTriggerUnavailable)
        #expect(handoff.openCalls.isEmpty)
        #expect(hideCount == 0)

        vm.openMatch()
        #expect(handoff.accessibilitySettingsOpens == 1)
        #expect(hideCount == 0)

        // Granting Accessibility and re-showing updates trust state immediately.
        handoff.isAccessibilityTrusted = true
        vm.prepareForShow()
        #expect(vm.isSpotlightAccessibilityTrusted)
        #expect(vm.activeTab == .scout)
    }

    @MainActor
    @Test("Missing Spotlight trigger surfaces Menu Bar guidance without hiding Scout")
    func unavailableTriggerShowsGuidance() throws {
        let handoff = FakeSpotlightHandoff(isAccessibilityTrusted: true)
        handoff.nextResult = .spotlightTriggerUnavailable
        let vm = try Self.makeViewModel(tabs: [.scout, .spotlight], handoff: handoff)
        var hideCount = 0
        vm.onHidePanel = { hideCount += 1 }
        vm.query = "airdrop"

        vm.cycleTab()
        #expect(vm.activeTab == .spotlight)
        #expect(vm.spotlightTriggerUnavailable)
        #expect(handoff.openCalls == ["airdrop"])
        #expect(hideCount == 0)

        vm.openSpotlightMenuBarSettings()
        #expect(handoff.menuBarSettingsOpens == 1)

        vm.prepareForShow()
        #expect(!vm.spotlightTriggerUnavailable)
    }

    @MainActor
    @Test("openInFinderSpotlight passes trimmed query to Finder fallback and hides Scout")
    func finderSpotlightFallback() throws {
        let handoff = FakeSpotlightHandoff(isAccessibilityTrusted: false)
        let vm = try Self.makeViewModel(tabs: [.scout, .spotlight], handoff: handoff)
        var hideCount = 0
        vm.onHidePanel = { hideCount += 1 }
        vm.query = "  tax return  "

        vm.openInFinderSpotlight()
        #expect(handoff.finderQueries == ["tax return"])
        #expect(hideCount == 1)
    }
}
