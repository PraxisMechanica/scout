import CoreServices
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

@Suite("Dynamic Launcher Tabs, Spotlight Source, Hidden Dot-Dirs, and Word-Boundary Ranking")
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

    @Test("NSMetadataSpotlightBackend.buildPredicate returns nil for empty and whitespace queries")
    func spotlightPredicateEmptyOrWhitespace() {
        #expect(NSMetadataSpotlightBackend.buildPredicate(for: ParsedQuery("")) == nil)
        #expect(NSMetadataSpotlightBackend.buildPredicate(for: ParsedQuery("   \t\n  ")) == nil)
        #expect(NSMetadataSpotlightBackend.buildPredicate(for: ParsedQuery("app:   ")) == nil)
    }

    @Test("NSMetadataSpotlightBackend.buildPredicate requires all terms across display name or text content")
    func spotlightPredicateMultiTermCompound() throws {
        let predicate = try #require(
            NSMetadataSpotlightBackend.buildPredicate(for: ParsedQuery("operating budget"))
        )
        let compound = try #require(predicate as? NSCompoundPredicate)
        #expect(compound.compoundPredicateType == .and)
        #expect(compound.subpredicates.count == 2)

        let displayNameKey = kMDItemDisplayName as String
        let textContentKey = kMDItemTextContent as String

        for (index, term) in ["operating", "budget"].enumerated() {
            let termGroup = try #require(compound.subpredicates[index] as? NSCompoundPredicate)
            #expect(termGroup.compoundPredicateType == .or)
            let format = termGroup.predicateFormat
            #expect(format.contains(displayNameKey))
            #expect(format.contains(textContentKey))
            #expect(format.contains("*\(term)*"))
        }
    }

    @Test("NSMetadataSpotlightBackend.buildPredicate escapes wildcards, quotes, and backslashes safely")
    func spotlightPredicateEscapesSpecialCharacters() throws {
        let rawTerm = #"a*b?c"d\e"#
        let escaped = NSMetadataSpotlightBackend.escapeLikeTerm(rawTerm)
        #expect(escaped == #"a\*b\?c\"d\\e"#)

        let predicate = try #require(
            NSMetadataSpotlightBackend.buildPredicate(for: ParsedQuery(rawTerm))
        )
        let compound = try #require(predicate as? NSCompoundPredicate)
        #expect(compound.compoundPredicateType == .or)
        #expect(compound.subpredicates.count == 2)

        // Confirm the predicate can be evaluated in memory without throwing an exception.
        let matchingObject: NSDictionary = [
            (kMDItemDisplayName as String): rawTerm,
            (kMDItemTextContent as String): "",
        ]
        #expect(predicate.evaluate(with: matchingObject))

        let nonMatchingObject: NSDictionary = [
            (kMDItemDisplayName as String): "axbyczdwe",
            (kMDItemTextContent as String): "",
        ]
        #expect(!predicate.evaluate(with: nonMatchingObject))
    }

    @Test("NSMetadataSpotlightBackend.buildPredicate applies kind filters using kMDItemContentTypeTree")
    func spotlightPredicateKindFilters() throws {
        let contentTypeKey = kMDItemContentTypeTree as String

        let appPredicate = try #require(
            NSMetadataSpotlightBackend.buildPredicate(for: ParsedQuery("app:preview"))
        )
        let appFormat = appPredicate.predicateFormat
        #expect(appFormat.contains(contentTypeKey))
        #expect(appFormat.contains("com.apple.application-bundle"))
        #expect(
            appPredicate.evaluate(with: [
                (kMDItemDisplayName as String): "Preview.app",
                (kMDItemTextContent as String): "",
                contentTypeKey: "com.apple.application-bundle",
            ] as NSDictionary)
        )
        #expect(
            !appPredicate.evaluate(with: [
                (kMDItemDisplayName as String): "Preview.pdf",
                (kMDItemTextContent as String): "",
                contentTypeKey: "com.adobe.pdf",
            ] as NSDictionary)
        )

        let dirPredicate = try #require(
            NSMetadataSpotlightBackend.buildPredicate(for: ParsedQuery("dir:contracts"))
        )
        let dirFormat = dirPredicate.predicateFormat
        #expect(dirFormat.contains(contentTypeKey))
        #expect(dirFormat.contains("public.folder"))
        #expect(
            dirPredicate.evaluate(with: [
                (kMDItemDisplayName as String): "Contracts",
                (kMDItemTextContent as String): "",
                contentTypeKey: "public.folder",
            ] as NSDictionary)
        )
        #expect(
            !dirPredicate.evaluate(with: [
                (kMDItemDisplayName as String): "Contracts.pdf",
                (kMDItemTextContent as String): "",
                contentTypeKey: "com.adobe.pdf",
            ] as NSDictionary)
        )

        let filePredicate = try #require(
            NSMetadataSpotlightBackend.buildPredicate(for: ParsedQuery("file:review"))
        )
        let fileFormat = filePredicate.predicateFormat
        #expect(fileFormat.contains(contentTypeKey))
        #expect(fileFormat.contains("NOT"))
        #expect(fileFormat.contains("public.folder"))
        #expect(fileFormat.contains("com.apple.application-bundle"))
        #expect(
            filePredicate.evaluate(with: [
                (kMDItemDisplayName as String): "Q1-Review.pdf",
                (kMDItemTextContent as String): "",
                contentTypeKey: "com.adobe.pdf",
            ] as NSDictionary)
        )
        #expect(
            !filePredicate.evaluate(with: [
                (kMDItemDisplayName as String): "Review",
                (kMDItemTextContent as String): "",
                contentTypeKey: "public.folder",
            ] as NSDictionary)
        )
        #expect(
            !filePredicate.evaluate(with: [
                (kMDItemDisplayName as String): "Review.app",
                (kMDItemTextContent as String): "",
                contentTypeKey: "com.apple.application-bundle",
            ] as NSDictionary)
        )
    }

    @Test("SpotlightSearchSource with StaticSpotlightBackend returns content snippets, filename ranges, and enforces filters and limits")
    func spotlightSourceStaticBackend() async throws {
        let backend = StaticSpotlightBackend(entries: StaticSpotlightBackend.sampleEntries)
        let source = SpotlightSearchSource(backend: backend)

        // Content match with contextual snippet.
        let contentHits = await source.search(query: ParsedQuery("operating budget"), limit: 10)
        #expect(contentHits.count == 1)
        let budgetHit = try #require(contentHits.first)
        #expect(budgetHit.item.name == "Q1-Financial-Review.pdf")
        #expect(budgetHit.matchSource == .fileContent)
        let snippet = try #require(budgetHit.snippet)
        #expect(snippet.localizedCaseInsensitiveContains("operating budget"))

        // Filename match with highlight ranges.
        let nameHits = await source.search(query: ParsedQuery("Financial"), limit: 10)
        let financialHit = try #require(nameHits.first { $0.item.name == "Q1-Financial-Review.pdf" })
        #expect(financialHit.matchSource == .filename)
        #expect(!financialHit.matchedRanges.isEmpty)

        // Kind filter restrictions.
        let appHits = await source.search(query: ParsedQuery("app:pre"), limit: 10)
        #expect(appHits.map(\.item.name) == ["Preview.app"])

        let dirHits = await source.search(query: ParsedQuery("dir:cont"), limit: 10)
        #expect(dirHits.map(\.item.name) == ["Contracts"])

        let fileOnlyEmpty = await source.search(query: ParsedQuery("file:Preview"), limit: 10)
        #expect(fileOnlyEmpty.isEmpty)

        // Limit enforcement and empty query guard.
        let limited = await source.search(query: ParsedQuery("e"), limit: 2)
        #expect(limited.count == 2)
        #expect(await source.search(query: ParsedQuery("   "), limit: 10).isEmpty)
        #expect(await source.search(query: ParsedQuery("operating budget"), limit: 0).isEmpty)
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
