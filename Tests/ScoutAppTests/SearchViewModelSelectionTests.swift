import Foundation
import Testing
@testable import ScoutApp
@testable import ScoutCore

@MainActor private final class StubRegistrar: HotKeyRegistering { func register(enablePrimary: Bool, enableFallback: Bool) -> HotKeyRegistrationResult { .none }; func unregisterAll() {} }
@MainActor private final class StubStore: SymbolicHotKeyStoring { func currentSpotlightEntry() throws -> [String: Any]? { nil }; func disableSpotlightCmdSpace() throws {}; func restoreSpotlightEntry(_ entry: [String: Any]?) throws {} }
@MainActor private final class StubPrefs: HotkeyPreferencesStoring { var cmdSpacePreference: CmdSpacePreference = .automatic; var enableOptionSpaceFallback = true; var restoreSpotlightOnQuit = true; var spotlightOwnership: SpotlightOwnershipRecord? }
@Suite("SearchViewModel Selection Recording")
struct SearchViewModelSelectionTests {
    @MainActor
    @Test("Records selection under resultsQuery on successful open and copyPath, never on reveal or failed open")
    func selectionRecordingGuardsAndRace() async throws {
        let engine = try SearchEngine(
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
        let alpha = IndexedItem(path: "/docs/alpha.md", name: "alpha.md", kind: .file)
        try engine.indexItemsImmediately([alpha])

        var shouldOpenSucceed = false
        var copied: [String] = []
        let vm = SearchViewModel(
            engine: engine,
            hotkeyCoordinator: ScoutHotkeyCoordinator(registrar: StubRegistrar(), store: StubStore(), preferences: StubPrefs()),
            openURL: { _ in shouldOpenSucceed },
            revealURLs: { _ in },
            copyText: { copied.append($0) }
        )

        vm.query = "alpha"
        for _ in 0..<50 where vm.matches.isEmpty {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(vm.resultsQuery == "alpha")
        #expect(vm.matches.first?.item.path == alpha.path)

        // Failed open and revealInFinder must not record.
        vm.openMatch(at: 0)
        vm.revealInFinder(at: 0)
        #expect((try engine.database.loadFrecencySignals(queryPrefix: "alpha"))[alpha.path] == nil)

        // Simulate stale resultsQuery while user has already typed a newer query.
        vm.query = "beta"
        shouldOpenSucceed = true
        vm.openMatch(at: 0)
        #expect((try engine.database.loadFrecencySignals(queryPrefix: "alpha"))[alpha.path]?.exactPhraseScore ?? 0 > 0)
        #expect((try engine.database.loadFrecencySignals(queryPrefix: "beta"))[alpha.path]?.exactPhraseScore ?? 0 == 0)

        // copyPath records under resultsQuery.
        vm.copyPath(at: 0)
        #expect(copied == [alpha.path])
        #expect((try engine.database.loadFrecencySignals(queryPrefix: "alpha"))[alpha.path]?.exactPhraseScore ?? 0 > 1.5)

        // revealInFinder on a System Setting opens its URL without recording selection.
        var openedURLs: [URL] = []
        let settingsEngine = try SearchEngine(
            config: SearchConfig(roots: [], excludedDirectoryNames: [], excludedPathPrefixes: [], databasePath: ":memory:", maxDepth: 1, maxIndexedItems: 10, enableVectorSearch: false, enableSystemSettings: true),
            systemSettingsCatalog: StaticSystemSettingsCatalog()
        )
        let svm = SearchViewModel(engine: settingsEngine, hotkeyCoordinator: ScoutHotkeyCoordinator(registrar: StubRegistrar(), store: StubStore(), preferences: StubPrefs()), openURL: { openedURLs.append($0); return true }, revealURLs: { _ in }, copyText: { _ in })
        svm.query = "blu"
        for _ in 0..<50 where svm.matches.isEmpty { try await Task.sleep(nanoseconds: 10_000_000) }
        let btIdx = try #require(svm.matches.firstIndex { $0.matchSource == .systemSetting && $0.item.name == "Bluetooth" })
        let btURL = try #require(svm.matches[btIdx].actionURL)
        svm.revealInFinder(at: btIdx)
        #expect(openedURLs.map(\.absoluteString) == [btURL])
        #expect((try settingsEngine.database.loadFrecencySignals(queryPrefix: "blu"))[btURL] == nil)
    }

    @MainActor
    @Test("Empty and whitespace queries show no results and collapse panel height across Scout and Spotlight while preserving app:")
    func emptyQueryHidesResultsAndCollapsesHeight() async throws {
        let engine = try SearchEngine(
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
        let calc = IndexedItem(path: "/System/Applications/Calculator.app", name: "Calculator.app", kind: .application)
        let alpha = IndexedItem(path: "/docs/alpha.md", name: "alpha.md", kind: .file)
        try engine.indexItemsImmediately([calc, alpha])
        engine.recordSelection(query: "alpha", item: alpha)

        let vm = SearchViewModel(
            engine: engine,
            hotkeyCoordinator: ScoutHotkeyCoordinator(registrar: StubRegistrar(), store: StubStore(), preferences: StubPrefs()),
            openURL: { _ in true },
            revealURLs: { _ in },
            copyText: { _ in }
        )
        let compactHeight = SearchHUDLayout.searchBarHeight
            + SearchHUDLayout.hairlineHeight
            + SearchHUDLayout.footerHeight
        vm.dismissedSpotlightBanner = true

        #expect(vm.activeBanner == nil)
        #expect(vm.matches.isEmpty)
        #expect(vm.resultsQuery == "")
        #expect(vm.desiredPanelHeight == compactHeight)

        vm.prepareForShow()
        try await Task.sleep(nanoseconds: 20_000_000)
        #expect(vm.matches.isEmpty)
        #expect(vm.resultsQuery == "")
        #expect(vm.desiredPanelHeight == compactHeight)

        // Spotlight tab shows the compact handoff card with no stale Scout results.
        let cardHeight = compactHeight + SearchHUDLayout.hairlineHeight + SearchHUDLayout.externalLauncherCardHeight
        vm.selectTab(.spotlight)
        if vm.activeTab == .spotlight {
            #expect(vm.matches.isEmpty)
            #expect(vm.resultsQuery == "")
            #expect(vm.desiredPanelHeight == cardHeight)
            vm.query = "   "
            #expect(vm.matches.isEmpty)
            #expect(vm.resultsQuery == "")
            #expect(vm.desiredPanelHeight == cardHeight)
        }

        // Explicit kind filter browsing still works on Scout.
        vm.selectTab(.scout)
        vm.query = "app:"
        for _ in 0..<50 where vm.matches.isEmpty {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(vm.matches.map(\.item.path) == [calc.path])
        #expect(vm.desiredPanelHeight > compactHeight)

        // Clearing back to empty or whitespace immediately drops results and collapses height.
        vm.clearQuery()
        #expect(vm.matches.isEmpty)
        #expect(vm.resultsQuery == "")
        #expect(vm.desiredPanelHeight == compactHeight)

        vm.query = "alpha"
        for _ in 0..<50 where vm.matches.isEmpty {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(vm.matches.first?.item.path == alpha.path)
        vm.query = "   "
        #expect(vm.matches.isEmpty)
        #expect(vm.resultsQuery == "")
        #expect(vm.desiredPanelHeight == compactHeight)
    }
}
