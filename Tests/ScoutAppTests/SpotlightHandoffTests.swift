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
    private(set) var accessibilityRequests = 0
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

    func requestAccessibilityAccess() {
        accessibilityRequests += 1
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
        handoff: FakeSpotlightHandoff,
        openExternalLauncher: @escaping (ExternalLauncher, String) -> Void = { _, _ in }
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
            openExternalLauncher: openExternalLauncher,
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

    @Test("SpotlightMenuBarMatcher computes valid menu bar icon centers and rejects invalid frames")
    func menuBarCenterGeometry() {
        #expect(
            SpotlightMenuBarMatcher.menuBarCenter(
                position: CGPoint(x: 1520, y: 4.5),
                size: CGSize(width: 34, height: 24)
            ) == CGPoint(x: 1537, y: 16.5)
        )
        #expect(SpotlightMenuBarMatcher.menuBarCenter(position: .zero, size: CGSize(width: 0, height: 24)) == nil)
        #expect(SpotlightMenuBarMatcher.menuBarCenter(position: .zero, size: CGSize(width: 34, height: -1)) == nil)
        #expect(SpotlightMenuBarMatcher.menuBarCenter(position: CGPoint(x: CGFloat.nan, y: 0), size: CGSize(width: 34, height: 24)) == nil)
        #expect(SpotlightMenuBarMatcher.menuBarCenter(position: .zero, size: CGSize(width: CGFloat.infinity, height: 24)) == nil)
    }

    @Test("SpotlightQueryTransfer prefers AXValue without touching clipboard and falls back to paste only on failure")
    func queryTransferFallback() {
        var axValues: [String] = []
        var pasted: [String] = []

        #expect(SpotlightQueryTransfer.transfer("   ", setAXValue: { axValues.append($0); return true }, pasteFallback: { pasted.append($0) }) == false)
        #expect(axValues.isEmpty)
        #expect(pasted.isEmpty)

        #expect(SpotlightQueryTransfer.transfer("  airdrop  ", setAXValue: { axValues.append($0); return true }, pasteFallback: { pasted.append($0) }) == true)
        #expect(axValues == ["airdrop"])
        #expect(pasted.isEmpty)

        #expect(SpotlightQueryTransfer.transfer("  notes  ", setAXValue: { axValues.append($0); return false }, pasteFallback: { pasted.append($0) }) == false)
        #expect(axValues == ["airdrop", "notes"])
        #expect(pasted == ["notes"])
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
    @Test("cycleTab and selectTab(.spotlight) immediately hide Scout and open real Spotlight even when Raycast is installed")
    func instantSpotlightHandoffWhenTrusted() throws {
        let raycast = try #require(ExternalLauncher.knownMacOSLaunchers.first { $0.id == "raycast" })
        let handoff = FakeSpotlightHandoff(isAccessibilityTrusted: true)
        let vm = try Self.makeViewModel(tabs: [.scout, .spotlight, .external(raycast)], handoff: handoff)
        var hideCount = 0
        vm.onHidePanel = { hideCount += 1 }
        vm.query = "  airdrop  "

        vm.cycleTab()
        #expect(vm.activeTab == .scout)
        #expect(handoff.openCalls == ["airdrop"])
        #expect(handoff.didInvokeBeforeShow)
        #expect(hideCount == 1)

        vm.selectTab(.spotlight)
        #expect(vm.activeTab == .scout)
        #expect(handoff.openCalls == ["airdrop", "airdrop"])
        #expect(hideCount == 2)
    }

    @MainActor
    @Test("selectTab(.spotlight) immediately requests Accessibility access without showing an intermediate card")
    func untrustedImmediatelyRequestsAccessibility() throws {
        let handoff = FakeSpotlightHandoff(isAccessibilityTrusted: false)
        let vm = try Self.makeViewModel(tabs: [.scout, .spotlight], handoff: handoff)
        var hideCount = 0
        vm.onHidePanel = { hideCount += 1 }
        vm.query = "airdrop"

        vm.cycleTab()
        #expect(vm.activeTab == .scout)
        #expect(handoff.accessibilityRequests == 1)
        #expect(handoff.openCalls.isEmpty)
        #expect(hideCount == 1)

        // Race/revoked permission during openRealSpotlight also requests Accessibility directly.
        handoff.isAccessibilityTrusted = true
        handoff.nextResult = .needsAccessibilityPermission
        vm.selectTab(.spotlight)
        #expect(vm.activeTab == .scout)
        #expect(handoff.accessibilityRequests == 2)
        #expect(hideCount == 2)
    }

    @MainActor
    @Test("Unavailable Spotlight trigger immediately falls back to Finder Spotlight with no dead-end card")
    func unavailableTriggerFallsBackToFinderSpotlight() throws {
        let handoff = FakeSpotlightHandoff(isAccessibilityTrusted: true)
        handoff.nextResult = .spotlightTriggerUnavailable
        let vm = try Self.makeViewModel(tabs: [.scout, .spotlight], handoff: handoff)
        var hideCount = 0
        vm.onHidePanel = { hideCount += 1 }
        vm.query = "  airdrop  "

        vm.selectTab(.spotlight)
        #expect(vm.activeTab == .scout)
        #expect(handoff.openCalls == ["airdrop"])
        #expect(handoff.finderQueries == ["airdrop"])
        #expect(vm.toastMessage == "Opened Finder Spotlight (show Spotlight in Menu Bar for HUD)")
        #expect(hideCount == 1)
    }

    @MainActor
    @Test("selectTab(.external(.raycast)) immediately hides Scout and opens Raycast with trimmed query")
    func externalLauncherHandsOffImmediately() throws {
        let raycast = try #require(ExternalLauncher.knownMacOSLaunchers.first { $0.id == "raycast" })
        let handoff = FakeSpotlightHandoff(isAccessibilityTrusted: true)
        var launched: [(ExternalLauncher, String)] = []
        var hideCount = 0
        let vm = try Self.makeViewModel(
            tabs: [.scout, .spotlight, .external(raycast)],
            handoff: handoff,
            openExternalLauncher: { launcher, query in
                launched.append((launcher, query))
            }
        )
        vm.onHidePanel = { hideCount += 1 }
        vm.query = "  notes  "

        vm.selectTab(.external(raycast))
        #expect(vm.activeTab == .scout)
        #expect(hideCount == 1)
        #expect(launched.count == 1)
        #expect(launched.first?.0 == raycast)
        #expect(launched.first?.1 == "notes")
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
