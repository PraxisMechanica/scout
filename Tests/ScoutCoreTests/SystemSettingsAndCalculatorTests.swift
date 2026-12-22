import Foundation
import Testing
@testable import ScoutCore

@Suite("System Settings, Calculator, Hidden Directories, and Path Boundaries")
struct SystemSettingsAndCalculatorTests {
    private func makeTempDirectory(prefix: String = "scout-v12-tests") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeSyntheticConfig(
        roots: [String],
        databasePath: String,
        skipHiddenDirectories: Bool = true
    ) -> SearchConfig {
        SearchConfig(
            roots: roots,
            excludedDirectoryNames: [".git", "node_modules", "target"],
            excludedPathPrefixes: [],
            databasePath: databasePath,
            maxDepth: 10,
            maxIndexedItems: 10_000,
            enableVectorSearch: false,
            skipHiddenDirectories: skipHiddenDirectories
        )
    }

    @Test("SystemSettingsSearchSource ranks panes and respects filters")
    func systemSettingsSearchSourceQueries() async throws {
        let source = SystemSettingsSearchSource(catalog: StaticSystemSettingsCatalog.sampleMacOS)

        let dateMatches = await source.search(query: ParsedQuery.parse("date and time"), limit: 10)
        let topDate = try #require(dateMatches.first)
        #expect(topDate.item.name == "Date & Time")
        #expect(topDate.matchSource == .systemSetting)
        #expect(topDate.actionURL == "x-apple.systempreferences:com.apple.Date-Time-Settings.extension")

        let wifiMatches = await source.search(query: ParsedQuery.parse("wifi"), limit: 10)
        #expect(wifiMatches.first?.item.name == "Wi-Fi")

        let hyphenWifiMatches = await source.search(query: ParsedQuery.parse("wi-fi"), limit: 10)
        #expect(hyphenWifiMatches.first?.item.name == "Wi-Fi")

        let tzMatches = await source.search(query: ParsedQuery.parse("time zone"), limit: 10)
        let topTZ = try #require(tzMatches.first)
        #expect(topTZ.item.name == "Date & Time")
        #expect(topTZ.item.parentName.hasPrefix("System Settings · "))

        let fdaMatches = await source.search(query: ParsedQuery.parse("full disk access"), limit: 10)
        #expect(fdaMatches.first?.item.name == "Privacy & Security")

        let settingFiltered = await source.search(query: ParsedQuery.parse("setting:keyb"), limit: 10)
        #expect(settingFiltered.map(\.item.name) == ["Keyboard"])

        let fileFiltered = await source.search(query: ParsedQuery.parse("file:date"), limit: 10)
        #expect(fileFiltered.isEmpty)
    }

    @Test("SearchEngine ranks Date & Time first and blocks mid-word candidate path matches")
    func searchEngineDateAndTimeScenario() async throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let root = "/Users/demo/Code"
        let dbPath = tempDir.appendingPathComponent("index.sqlite3").path
        let config = makeSyntheticConfig(roots: [root], databasePath: dbPath)

        let fs = InMemoryFileSystem(config: config)
        fs.addFolder(at: root)
        fs.addFile(at: "/Users/demo/Code/.hermes-download-dev/zip-candidate-source/hermes_time.py")
        fs.addFile(at: "/Users/demo/Code/project/zip-candidate-source/hermes_time.py")
        fs.addFile(at: "/Users/demo/Code/project/notes.txt")

        let engine = try SearchEngine(
            config: config,
            extraSources: [
                SystemSettingsSearchSource(catalog: StaticSystemSettingsCatalog.sampleMacOS),
                CalculatorSearchSource(),
            ],
            crawler: fs,
            watcherFactory: fs
        )
        defer { engine.stop() }

        await engine.start()

        let response = await engine.search("date and time", limit: 20)
        let first = try #require(response.matches.first)
        #expect(first.item.name == "Date & Time")
        #expect(first.matchSource == .systemSetting)
        #expect(first.actionURL == "x-apple.systempreferences:com.apple.Date-Time-Settings.extension")
        #expect(!response.matches.contains { $0.item.path.hasSuffix("hermes_time.py") })

        let fileOnlyResponse = await engine.search("file:date", limit: 20)
        #expect(!fileOnlyResponse.matches.contains { $0.matchSource == .systemSetting })
        #expect(!fileOnlyResponse.matches.contains { $0.item.path.hasSuffix("hermes_time.py") })

        let settingOnlyResponse = await engine.search("setting:keyb", limit: 20)
        #expect(settingOnlyResponse.matches.map(\.item.name) == ["Keyboard"])
    }

    @Test("MacOSSystemSettingsCatalog discovers Date & Time pane on macOS")
    func macOSSystemSettingsCatalogLoadsPanes() {
        let panes = MacOSSystemSettingsCatalog().loadPanes()
        #expect(!panes.isEmpty)
        #expect(panes.contains { $0.bundleID == "com.apple.Date-Time-Settings.extension" })
    }

    @Test("CalculatorSearchSource evaluates arithmetic, powers, percents, and rejects non-math")
    func calculatorEvaluationAndRejections() async throws {
        let calc = CalculatorSearchSource()

        let expected: [(query: String, value: String)] = [
            ("(42 + 8) / 5", "10"),
            ("2 ^ 3 ^ 2", "512"),
            ("15% of 85", "12.75"),
            ("100 + 15%", "115"),
            ("100 - 20%", "80"),
            ("1,200 * 1.08", "1296"),
            ("0.1 + 0.2", "0.3"),
            ("calc: 42", "42"),
        ]

        for (raw, want) in expected {
            let matches = await calc.search(query: ParsedQuery.parse(raw), limit: 5)
            let match = try #require(matches.first, "Expected calculator result for '\(raw)'")
            #expect(match.matchSource == .calculator)
            #expect(match.item.kind == .calculator)
            #expect(match.copyValue == want, "Query '\(raw)' produced '\(match.copyValue ?? "nil")', expected '\(want)'")
            #expect(match.item.name == "= \(want)")
        }

        let rejected = [
            "10 / 0",
            "2025",
            "budget_2025.xlsx",
            "2025-report",
            "v2.1",
            "file: 2+2",
        ]

        for raw in rejected {
            let matches = await calc.search(query: ParsedQuery.parse(raw), limit: 5)
            #expect(matches.isEmpty, "Expected no calculator result for '\(raw)'")
        }
    }

    @Test("InMemoryFileSystem skips hidden directories while indexing regular dotfiles")
    func inMemoryHiddenDirectorySkipping() {
        let root = "/Users/demo/Workspace"
        let config = makeSyntheticConfig(
            roots: [root],
            databasePath: ":memory:",
            skipHiddenDirectories: true
        )
        let fs = InMemoryFileSystem(config: config)
        fs.addFolder(at: root)
        fs.addFile(at: "\(root)/.zshrc")
        fs.addFile(at: "\(root)/.hidden-worktree/foo.swift")
        fs.addFile(at: "\(root)/src/main.swift")

        let paths = Set(fs.crawl().items.map(\.path))
        #expect(paths.contains("\(root)/.zshrc"))
        #expect(paths.contains("\(root)/src/main.swift"))
        #expect(!paths.contains("\(root)/.hidden-worktree/foo.swift"))
        #expect(!paths.contains("\(root)/.hidden-worktree"))
    }

    @Test("APFSCrawler skips hidden directories while indexing regular dotfiles")
    func apfsCrawlerHiddenDirectorySkipping() throws {
        let tempDir = try makeTempDirectory(prefix: "scout-apfs-hidden")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fm = FileManager.default
        let hiddenDir = tempDir.appendingPathComponent(".hidden-worktree", isDirectory: true)
        let srcDir = tempDir.appendingPathComponent("src", isDirectory: true)
        try fm.createDirectory(at: hiddenDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: srcDir, withIntermediateDirectories: true)

        let zshrc = tempDir.appendingPathComponent(".zshrc")
        let hiddenFile = hiddenDir.appendingPathComponent("foo.swift")
        let regularFile = srcDir.appendingPathComponent("main.swift")
        try Data("export PATH=/usr/bin\n".utf8).write(to: zshrc)
        try Data("let hidden = true\n".utf8).write(to: hiddenFile)
        try Data("let visible = true\n".utf8).write(to: regularFile)

        let rootPath = tempDir.path
        let config = makeSyntheticConfig(
            roots: [rootPath],
            databasePath: ":memory:",
            skipHiddenDirectories: true
        )
        let crawler = APFSCrawler(config: config)
        let names = Set(crawler.crawl().items.map(\.name))

        #expect(names.contains(".zshrc"))
        #expect(names.contains("main.swift"))
        #expect(!names.contains("foo.swift"))
        #expect(!names.contains(".hidden-worktree"))
    }

    @Test("FuzzyMatcher enforces word boundaries on parent paths and folds non-breaking hyphens")
    func fuzzyPathBoundariesAndUnicodeHyphen() {
        let candidatePathItem = IndexedItem(
            id: 1,
            path: "/Users/demo/project/zip-candidate-source/hermes_time.py",
            kind: .file
        )
        #expect(FuzzyMatcher.score(query: ParsedQuery.parse("date"), item: candidatePathItem) == nil)

        let handoffItem = IndexedItem(
            id: 2,
            path: "/Users/demo/project/handoff/notes.txt",
            kind: .file
        )
        #expect(FuzzyMatcher.score(query: ParsedQuery.parse("and"), item: handoffItem) == nil)

        let segmentBoundaryItem = IndexedItem(
            id: 3,
            path: "/Users/test/2025-date-notes/summary.md",
            kind: .file
        )
        let boundaryMatch = FuzzyMatcher.score(query: ParsedQuery.parse("date"), item: segmentBoundaryItem)
        #expect(boundaryMatch != nil)

        let nonBreakingHyphenItem = IndexedItem(
            id: 4,
            path: "/System/Library/ExtensionKit/Extensions/Wi\u{2011}Fi.appex",
            name: "Wi\u{2011}Fi",
            kind: .systemSetting
        )
        let wifiMatch = FuzzyMatcher.score(query: ParsedQuery.parse("wi-fi"), item: nonBreakingHyphenItem)
        #expect(wifiMatch != nil)
    }
}
