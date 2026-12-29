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
}
