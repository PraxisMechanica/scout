import Foundation
import Testing
@testable import ScoutCore

private struct StubLauncherChecker: LauncherAvailabilityChecking {
    let installedIDs: Set<String>

    func installedURL(for launcher: ExternalLauncher) -> URL? {
        guard installedIDs.contains(launcher.id) else {
            return nil
        }
        return URL(fileURLWithPath: "/Applications/\(launcher.displayName).app")
    }
}

@Suite("Dynamic Launcher Tabs, Hidden Dot-Dirs, and Word-Boundary Ranking")
struct LauncherTabsAndRankingTests {
    @Test("InstalledLauncherRegistry returns only Scout and Spotlight when no external launchers are installed")
    func registryZeroInstalled() {
        let registry = InstalledLauncherRegistry()
        let checker = StubLauncherChecker(installedIDs: [])

        #expect(registry.installedLaunchers(using: checker).isEmpty)
        #expect(registry.availableTabs(using: checker) == [.scout, .spotlight])
    }

    @Test("InstalledLauncherRegistry includes a single installed external launcher after Spotlight")
    func registrySingleInstalled() throws {
        let registry = InstalledLauncherRegistry()
        let alfred = try #require(ExternalLauncher.knownMacOSLaunchers.first { $0.id == "alfred" })
        let checker = StubLauncherChecker(installedIDs: [alfred.id])

        #expect(registry.installedLaunchers(using: checker) == [alfred])
        #expect(registry.availableTabs(using: checker) == [.scout, .spotlight, .external(alfred)])
    }

    @Test("InstalledLauncherRegistry preserves catalog order for multiple installed launchers")
    func registryMultipleInstalledInCatalogOrder() throws {
        let registry = InstalledLauncherRegistry()
        let raycast = try #require(ExternalLauncher.knownMacOSLaunchers.first { $0.id == "raycast" })
        let alfred = try #require(ExternalLauncher.knownMacOSLaunchers.first { $0.id == "alfred" })
        let launchbar = try #require(ExternalLauncher.knownMacOSLaunchers.first { $0.id == "launchbar" })

        // Provide IDs in non-catalog order through the set and confirm output follows catalog order.
        let checker = StubLauncherChecker(installedIDs: [launchbar.id, alfred.id, raycast.id])

        #expect(registry.installedLaunchers(using: checker) == [raycast, alfred, launchbar])
        #expect(
            registry.availableTabs(using: checker) == [
                .scout,
                .spotlight,
                .external(raycast),
                .external(alfred),
                .external(launchbar),
            ]
        )
    }

    @Test("SearchTab distinguishes Scout, Spotlight, and external launchers")
    func searchTabMetadata() throws {
        let raycast = try #require(ExternalLauncher.knownMacOSLaunchers.first { $0.id == "raycast" })
        #expect(SearchTab.scout.id == "scout")
        #expect(SearchTab.scout.displayName == "Scout")
        #expect(!SearchTab.scout.isExternal)

        #expect(SearchTab.spotlight.id == "spotlight")
        #expect(SearchTab.spotlight.displayName == "Spotlight")
        #expect(!SearchTab.spotlight.isExternal)

        #expect(SearchTab.external(raycast).id == "external:raycast")
        #expect(SearchTab.external(raycast).displayName == "Raycast")
        #expect(SearchTab.external(raycast).isExternal)
    }

    @Test("InMemoryFileSystem skips hidden dot-directories while indexing regular dotfiles when skipHiddenDirectories is true")
    func inMemorySkipsHiddenDirectoriesButKeepsDotfiles() {
        let root = "/Users/test"
        let config = SearchConfig(
            roots: [root],
            excludedDirectoryNames: [],
            excludedPathPrefixes: [],
            databasePath: ":memory:",
            maxDepth: 6,
            maxIndexedItems: 100,
            enableVectorSearch: false,
            skipHiddenDirectories: true
        )

        let fs = InMemoryFileSystem(
            config: config,
            initialEntries: [
                .init(path: "\(root)/.zshrc", kind: .file, size: 128),
                .init(path: "\(root)/.hermes-download-dev", kind: .folder),
                .init(path: "\(root)/.hermes-download-dev/hermes_time.py", kind: .file, size: 256),
                .init(path: "\(root)/Documents", kind: .folder),
                .init(path: "\(root)/Documents/notes.md", kind: .file, size: 64),
            ]
        )

        let indexedPaths = Set(fs.crawl().items.map(\.path))
        #expect(indexedPaths.contains("\(root)/.zshrc"))
        #expect(indexedPaths.contains("\(root)/Documents/notes.md"))
        #expect(!indexedPaths.contains("\(root)/.hermes-download-dev"))
        #expect(!indexedPaths.contains("\(root)/.hermes-download-dev/hermes_time.py"))
        #expect(fs.statItem(at: "\(root)/.hermes-download-dev") == nil)
        #expect(fs.statItem(at: "\(root)/.zshrc") != nil)
    }

    @Test("APFSCrawler skips hidden dot-directories while indexing regular dotfiles when skipHiddenDirectories is true")
    func apfsCrawlerSkipsHiddenDirectoriesButKeepsDotfiles() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory
            .appendingPathComponent("scout-hidden-test-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let dotfileURL = tempRoot.appendingPathComponent(".zshrc")
        let hiddenDirURL = tempRoot.appendingPathComponent(".hermes-download-dev", isDirectory: true)
        let hiddenFileURL = hiddenDirURL.appendingPathComponent("hermes_time.py")
        let visibleDirURL = tempRoot.appendingPathComponent("notes", isDirectory: true)
        let visibleFileURL = visibleDirURL.appendingPathComponent("summary.md")

        try fm.createDirectory(at: hiddenDirURL, withIntermediateDirectories: true)
        try fm.createDirectory(at: visibleDirURL, withIntermediateDirectories: true)
        try Data("export PATH=/usr/bin".utf8).write(to: dotfileURL)
        try Data("print('time')".utf8).write(to: hiddenFileURL)
        try Data("# summary".utf8).write(to: visibleFileURL)

        let rootPath = APFSCrawler.normalizePath(tempRoot.path)
        let config = SearchConfig(
            roots: [rootPath],
            excludedDirectoryNames: [],
            excludedPathPrefixes: [],
            databasePath: ":memory:",
            maxDepth: 6,
            maxIndexedItems: 100,
            enableVectorSearch: false,
            skipHiddenDirectories: true
        )

        let crawler = APFSCrawler(config: config)
        let result = crawler.crawl()
        let indexedPaths = Set(result.items.map(\.path))

        #expect(indexedPaths.contains(APFSCrawler.normalizePath(dotfileURL.path)))
        #expect(indexedPaths.contains(APFSCrawler.normalizePath(visibleFileURL.path)))
        #expect(!indexedPaths.contains(APFSCrawler.normalizePath(hiddenDirURL.path)))
        #expect(!indexedPaths.contains(APFSCrawler.normalizePath(hiddenFileURL.path)))
        #expect(crawler.statItem(at: hiddenDirURL.path) == nil)
        #expect(crawler.statItem(at: dotfileURL.path) != nil)
    }

    @Test("FuzzyMatcher enforces path word boundaries and folds Unicode hyphens")
    func fuzzyMatcherPathBoundariesAndUnicodeHyphenFolding() throws {
        // Reject mid-word matches inside parent directories ("c-and-i-date" and "h-and-off").
        let zipCandidate = IndexedItem(
            id: 1,
            path: "/Users/test/work/zip-candidate-source/hermes_time.py",
            kind: .file
        )
        #expect(FuzzyMatcher.score(query: ParsedQuery("date and time"), item: zipCandidate) == nil)

        let handoffParent = IndexedItem(
            id: 2,
            path: "/Users/test/work/test_handoff_slow_dispatch_timeout/hermes_time.py",
            kind: .file
        )
        #expect(FuzzyMatcher.score(query: ParsedQuery("and time"), item: handoffParent) == nil)

        // Accept segment-boundary match in a parent directory path.
        let dateNotes = IndexedItem(
            id: 3,
            path: "/Users/test/2025-date-notes/summary.md",
            kind: .file
        )
        let boundaryMatch = try #require(FuzzyMatcher.score(query: ParsedQuery("date"), item: dateNotes))
        #expect(boundaryMatch.score > 0)

        // Fold non-breaking hyphen (U+2011) so "Wi‑Fi" matches "wi-fi".
        let wifiFile = IndexedItem(
            id: 4,
            path: "/Users/test/Settings/wi-fi-diagnostics.txt",
            kind: .file
        )
        let wifiMatch = try #require(FuzzyMatcher.score(query: ParsedQuery("Wi\u{2011}Fi"), item: wifiFile))
        #expect(wifiMatch.score > 0)
        #expect(wifiMatch.isExactOrPrefix)
    }
}
