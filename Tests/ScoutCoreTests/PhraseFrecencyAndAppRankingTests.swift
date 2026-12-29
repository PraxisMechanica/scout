import Foundation
import SQLite3
import Testing
@testable import ScoutCore

private struct FixedVectorEmbedder: TextEmbedder {
    let modelID = "fixed-test-embedder"
    let dimension = 4
    let vectors: [String: [Float]]
    func embed(text: String) -> [Float]? { vectors[text.lowercased()] ?? [0, 0, 0, 1] }
    func embed(weightedTerms: [(term: String, weight: Float)]) -> [Float]? {
        for entry in weightedTerms where entry.term.lowercased() != "cal" {
            if let vector = vectors[entry.term.lowercased()] { return vector }
        }
        return [1, 0, 0, 0]
    }
}

@Suite("Phrase Frecency and Application Ranking")
struct PhraseFrecencyAndAppRankingTests {
    private static let baseTime: Double = Date().timeIntervalSince1970 - 600

    private func makeEngine(
        databasePath: String = ":memory:",
        embedder: any TextEmbedder = HybridWordEmbedder(),
        weights: HybridRanker.Weights = .default,
        enableVectorSearch: Bool = true,
        enableSystemSettings: Bool = false
    ) throws -> SearchEngine {
        try SearchEngine(
            config: SearchConfig(roots: [], excludedDirectoryNames: [], excludedPathPrefixes: [], databasePath: databasePath, maxDepth: 2, maxIndexedItems: 20_000, enableVectorSearch: enableVectorSearch, enableSystemSettings: enableSystemSettings),
            embedder: embedder,
            weights: weights,
            systemSettingsCatalog: StaticSystemSettingsCatalog()
        )
    }

    private func makeTempDBPath() throws -> (dir: URL, path: String) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("scout-phrase-lru-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return (dir, dir.appendingPathComponent("index.sqlite3").path)
    }

    private func rank(_ items: [IndexedItem], query: String, engine: SearchEngine, now: Double) throws -> [SearchMatch] {
        let parsed = ParsedQuery(query)
        let prepared = FuzzyMatcher.prepare(parsed)
        let signals = try engine.database.loadFrecencySignals(queryPrefix: parsed.lowercase, now: now)
        let candidates = items.map { item -> HybridRanker.CandidateSignals in
            let sig = signals[item.path] ?? .zero
            return .init(item: item, lexical: FuzzyMatcher.score(prepared: prepared, item: item), semanticSimilarity: nil, frecency: sig.globalScore, frecencySignal: sig)
        }
        return HybridRanker.rank(candidates: candidates, query: parsed, limit: items.count)
    }

    @Test("Stock apps outrank vector noise on prefix; single selection promotes Calculator over Calendar")
    func calAppPriorityOverVectorNoise() async throws {
        let embedder = FixedVectorEmbedder(vectors: ["cal": [0, 1, 0, 0], "py": [0, 0.99, 0.14, 0], "calculator": [0, 0.15, 0.99, 0], "calendar": [0, 0.15, 0.99, 0]])
        let engine = try makeEngine(embedder: embedder, enableVectorSearch: true)
        let _: (String, IndexedItem) -> Void = engine.recordSelection
        let _: (String, SearchMatch) -> Void = engine.recordSelection
        let calc = IndexedItem(path: "/System/Applications/Calculator.app", name: "Calculator.app", kind: .application)
        let calApp = IndexedItem(path: "/System/Applications/Calendar.app", name: "Calendar.app", kind: .application)
        let noisy = IndexedItem(path: "/work/cal_fe_20x5.py", name: "cal_fe_20x5.py", kind: .file)
        try engine.indexItemsImmediately([noisy, calc, calApp], embedSynchronously: true)

        let before = await engine.search("cal", limit: 10)
        let noisyMatch = try #require(before.matches.first { $0.item.path == noisy.path })
        let calcBefore = try #require(before.matches.first { $0.item.path == calc.path })
        let calBefore = try #require(before.matches.first { $0.item.path == calApp.path })
        #expect(noisyMatch.semanticScore > 0)
        #expect(calcBefore.score > noisyMatch.score && calBefore.score > noisyMatch.score)

        engine.recordSelection(query: "cal", item: calc, now: Self.baseTime)
        let after = await engine.search("cal", limit: 10)
        #expect(after.matches.first?.item.path == calc.path)
    }

    @Test("Phrase isolation, prefix transfer, frecencyWeight=0, and Unicode NFC/NFD consolidation")
    func phraseIsolationPrefixTransferAndGlobalBounds() async throws {
        let calc = IndexedItem(path: "/System/Applications/Calculator.app", name: "Calculator.app", kind: .application)
        let calFile = IndexedItem(path: "/work/cal_fe_20x5.py", name: "cal_fe_20x5.py", kind: .file)
        let rubric = IndexedItem(path: "/docs/rubric.pdf", name: "rubric.pdf", kind: .file)
        let calcDoc = IndexedItem(path: "/docs/calc_sheet.md", name: "calc_sheet.md", kind: .file)
        let engine = try makeEngine(enableVectorSearch: false)
        try engine.indexItemsImmediately([calc, calFile, rubric, calcDoc])

        for i in 0..<20 { engine.recordSelection(query: "rubric", item: rubric, now: Self.baseTime + Double(i)) }
        engine.recordSelection(query: "cal", item: calFile, now: Self.baseTime + 30)
        let calResults = await engine.search("cal", limit: 10)
        #expect(calResults.matches.first?.item.path == calFile.path)
        #expect(!calResults.matches.contains { $0.item.path == rubric.path })
        let rubricResults = await engine.search("rubric", limit: 10)
        #expect(rubricResults.matches.first?.item.path == rubric.path)

        let prefixEngine = try makeEngine(enableVectorSearch: false)
        try prefixEngine.indexItemsImmediately([calcDoc, calFile])
        prefixEngine.recordSelection(query: "calc", item: calcDoc, now: Self.baseTime)
        let calcSignal = try #require(try prefixEngine.database.loadFrecencySignals(queryPrefix: "cal", now: Self.baseTime)[calcDoc.path])
        #expect(calcSignal.prefixPhraseScore > 0)
        #expect(HybridRanker.frecencyBoost(for: calcSignal) > HybridRanker.frecencyBoost(for: calcSignal, weights: .init(prefixPhraseWeight: 0)))
        #expect(HybridRanker.frecencyBoost(for: calcSignal, weights: .init(frecencyWeight: 0)) == 0)

        // Legacy NFD rows consolidate into NFC row on next selection instead of resetting to 1.
        let (dir, dbPath) = try makeTempDBPath()
        defer { try? FileManager.default.removeItem(at: dir) }
        var rawDB: OpaquePointer?
        _ = try IndexDatabase(path: dbPath)
        #expect(sqlite3_open_v2(dbPath, &rawDB, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
        let nfdPath = "/docs/cafe\u{0301}.md"
        let sql = "INSERT INTO frecency (query_prefix, item_path, score, last_used) VALUES ('caf\u{00E9}', '\(nfdPath)', 10.0, \(Self.baseTime)), ('', '\(nfdPath)', 10.0, \(Self.baseTime));"
        #expect(sqlite3_exec(rawDB, sql, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(rawDB)
        let migrated = try IndexDatabase(path: dbPath)
        try migrated.recordSelection(queryPrefix: "cafe\u{0301}", itemPath: nfdPath, now: Self.baseTime + 10)
        let nfcSig = try #require(try migrated.loadFrecencySignals(queryPrefix: "caf\u{00E9}", now: Self.baseTime + 10)["/docs/caf\u{00E9}.md"])
        #expect(nfcSig.exactPhraseScore > 10.9 && nfcSig.globalScore > 10.9)
    }

    @Test("Final rankings: 10-click habits resist 1 accidental click and flip cleanly after 4 clicks at +48h")
    func lruRecencySwitchAndEntrenchedHabit48h() throws {
        let plus48h = 48.0 * 3_600.0
        // (a) 10-click Calculator vs 4-click file at +48h.
        let calc = IndexedItem(path: "/System/Applications/Calculator.app", name: "Calculator.app", kind: .application)
        let calFile = IndexedItem(path: "/work/cal_fe_20x5.py", name: "cal_fe_20x5.py", kind: .file)
        let appEngine = try makeEngine(enableVectorSearch: false)
        try appEngine.indexItemsImmediately([calc, calFile])
        for i in 0..<10 { appEngine.recordSelection(query: "cal", item: calc, now: Self.baseTime + Double(i)) }
        for i in 0..<4 { appEngine.recordSelection(query: "cal", item: calFile, now: Self.baseTime + 20 + Double(i)) }
        #expect(try rank([calc, calFile], query: "cal", engine: appEngine, now: Self.baseTime + 25).first?.item.path == calFile.path)
        #expect(try rank([calc, calFile], query: "cal", engine: appEngine, now: Self.baseTime + 25 + plus48h).first?.item.path == calFile.path)

        // (b) 10-click short file vs 4-click longer file at +48h.
        let shortA = IndexedItem(path: "/docs/alpha_a.md", name: "alpha_a.md", kind: .file)
        let longB = IndexedItem(path: "/docs/alpha_quarterly_report_2026.md", name: "alpha_quarterly_report_2026.md", kind: .file)
        let fileEngine = try makeEngine(enableVectorSearch: false)
        try fileEngine.indexItemsImmediately([shortA, longB])
        for i in 0..<10 { fileEngine.recordSelection(query: "alpha", item: shortA, now: Self.baseTime + Double(i)) }
        fileEngine.recordSelection(query: "alpha", item: longB, now: Self.baseTime + 20)
        #expect(try rank([shortA, longB], query: "alpha", engine: fileEngine, now: Self.baseTime + 20).first?.item.path == shortA.path)
        for i in 1...3 { fileEngine.recordSelection(query: "alpha", item: longB, now: Self.baseTime + 20 + Double(i)) }
        #expect(try rank([shortA, longB], query: "alpha", engine: fileEngine, now: Self.baseTime + 25).first?.item.path == longB.path)
        #expect(try rank([shortA, longB], query: "alpha", engine: fileEngine, now: Self.baseTime + 25 + plus48h).first?.item.path == longB.path)

        // (c) 10-click file resists 1 accidental click on Calculator.
        let guardEngine = try makeEngine(enableVectorSearch: false)
        try guardEngine.indexItemsImmediately([calc, calFile])
        for i in 0..<10 { guardEngine.recordSelection(query: "cal", item: calFile, now: Self.baseTime + Double(i)) }
        guardEngine.recordSelection(query: "cal", item: calc, now: Self.baseTime + 20)
        #expect(try rank([calc, calFile], query: "cal", engine: guardEngine, now: Self.baseTime + 20).first?.item.path == calFile.path)
    }

    @Test("Vector-admitted selected item past candidate cap recovers lexical score and preserves semantic score")
    func vectorAdmittedSelectedItemRecoversLexicalScore() async throws {
        let embedder = FixedVectorEmbedder(vectors: ["cal": [0, 1, 0, 0], "selected": [0, 0.99, 0.14, 0], "calendar": [0, 0.10, 0.99, 0]])
        let engine = try makeEngine(embedder: embedder, enableVectorSearch: true)
        let calendar = IndexedItem(path: "/System/Applications/Calendar.app", name: "Calendar.app", kind: .application)
        let target = IndexedItem(path: "/docs/cal_zzz_selected.md", name: "cal_zzz_selected.md", kind: .file)
        let fillers = (0..<460).map { IndexedItem(path: String(format: "/fill/cal_%03d.txt", $0), name: String(format: "cal_%03d.txt", $0), kind: .file) }
        try engine.indexItemsImmediately(fillers + [calendar, target], embedSynchronously: true)
        engine.recordSelection(query: "cal", item: target, now: Self.baseTime)
        let first = try #require((await engine.search("cal", limit: 10)).matches.first)
        #expect(first.item.path == target.path && first.lexicalScore > 0 && first.semanticScore > 0)
    }

    @Test("System Settings and filesystem items share the exact same frecency boost scale")
    func unifiedSettingsAndFilesystemScale() async throws {
        let engine = try makeEngine(enableVectorSearch: false, enableSystemSettings: true)
        let btApp = IndexedItem(path: "/System/Applications/Utilities/Bluetooth File Exchange.app", name: "Bluetooth File Exchange.app", kind: .application)
        try engine.indexItemsImmediately([btApp])
        let btSetting = try #require((await engine.search("blu", limit: 10)).matches.first { $0.matchSource == .systemSetting && $0.item.name == "Bluetooth" })
        engine.recordSelection(query: "blu", match: btSetting, now: Self.baseTime)
        engine.recordSelection(query: "blu", item: btApp, now: Self.baseTime)
        let oneEach = await engine.search("blu", limit: 10)
        let settingBoost = try #require(oneEach.matches.first { $0.id == btSetting.id }?.frecencyScore)
        let appBoost = try #require(oneEach.matches.first { $0.item.path == btApp.path }?.frecencyScore)
        #expect(settingBoost > 400 && appBoost > 400 && max(settingBoost, appBoost) / min(settingBoost, appBoost) < 1.5)

        let habitEngine = try makeEngine(enableVectorSearch: false, enableSystemSettings: true)
        try habitEngine.indexItemsImmediately([btApp])
        for i in 0..<4 { habitEngine.recordSelection(query: "blu", match: btSetting, now: Self.baseTime + Double(i)) }
        habitEngine.recordSelection(query: "blu", item: btApp, now: Self.baseTime + 10)
        let after = await habitEngine.search("blu", limit: 10)
        #expect(after.matches.first?.matchSource == .systemSetting && after.matches.first?.item.name == "Bluetooth")
    }

    @Test("Empty queries return no results while candidate-cap recall survives SQLite reopen for non-empty and kind-filter queries")
    func candidateCapRecallAndWalPersistence() async throws {
        let (dir, dbPath) = try makeTempDBPath()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fillers = (0..<460).map { IndexedItem(path: String(format: "/cap/cap_%03d.txt", $0), name: String(format: "cap_%03d.txt", $0), kind: .file) }
        let target = IndexedItem(path: "/cap/cap_zzz_999_target.md", name: "cap_zzz_999_target.md", kind: .file)
        let appFillers = (0..<420).map { IndexedItem(path: String(format: "/Applications/App%03d.app", $0), name: String(format: "App%03d.app", $0), kind: .application) }
        let targetApp = IndexedItem(path: "/Applications/ZetaApp.app", name: "ZetaApp.app", kind: .application)
        do {
            let engine = try makeEngine(databasePath: dbPath, enableVectorSearch: false)
            try engine.indexItemsImmediately(fillers + [target] + appFillers + [targetApp])
            engine.recordSelection(query: "cap", item: target, now: Self.baseTime)
            engine.recordSelection(query: "zeta", item: targetApp, now: Self.baseTime + 1)
        }
        let reopened = try makeEngine(databasePath: dbPath, enableVectorSearch: false)
        reopened.trigramIndex.rebuild(items: try reopened.database.loadAllItems())
        #expect((await reopened.search("cap", limit: 10)).matches.first?.item.path == target.path)
        #expect((await reopened.search("", limit: 10)).matches.isEmpty)
        #expect((await reopened.search("   ", limit: 10)).matches.isEmpty)
        #expect((await reopened.search("app:", limit: 10)).matches.first?.item.path == targetApp.path)
    }

    @Test("Populated history benchmark stays <2ms for matching cal* and app: kind filter with 5,000 selections")
    func populatedHistoryBenchmark() async throws {
        let engine = try makeEngine(enableVectorSearch: false)
        let items = (0..<10_000).map { i -> IndexedItem in
            if i >= 9_500 { return IndexedItem(path: "/Applications/Tool\(i).app", name: "Tool\(i).app", kind: .application) }
            let name = i < 2_000 ? "cal_\(i).swift" : "item_\(i).swift"
            return IndexedItem(path: "/bench/\(name)", name: name, kind: .file)
        }
        try engine.indexItemsImmediately(items)
        let db = engine.database
        for i in 0..<2_000 { try db.recordSelection(queryPrefix: "cal\(i)", itemPath: items[i].path, now: Self.baseTime + Double(i)) }
        for i in 0..<3_000 { try db.recordSelection(queryPrefix: "zz\(i)", itemPath: items[2_000 + i].path, now: Self.baseTime + Double(i)) }

        let sampleCount = 9
        let clock = ContinuousClock()
        var calSamples: [Double] = []
        calSamples.reserveCapacity(sampleCount)
        var calCount = 0
        for _ in 0..<sampleCount {
            let start = clock.now
            calCount = (await engine.search("cal", limit: 25)).matches.count
            let dur = start.duration(to: clock.now)
            calSamples.append(Double(dur.components.seconds) * 1_000.0 + Double(dur.components.attoseconds) / 1e15)
        }
        calSamples.sort()
        let calMs = calSamples[sampleCount / 2]

        var appSamples: [Double] = []
        appSamples.reserveCapacity(sampleCount)
        var appCount = 0
        for _ in 0..<sampleCount {
            let start = clock.now
            appCount = (await engine.search("app:", limit: 25)).matches.count
            let dur = start.duration(to: clock.now)
            appSamples.append(Double(dur.components.seconds) * 1_000.0 + Double(dur.components.attoseconds) / 1e15)
        }
        appSamples.sort()
        let appMs = appSamples[sampleCount / 2]

        #expect(calCount == 25 && appCount == 25)
        print(String(format: "BENCH_POPULATED_CAL_MS=%.3f (max=%.3f) BENCH_POPULATED_APP_MS=%.3f (max=%.3f)", calMs, calSamples[sampleCount - 1], appMs, appSamples[sampleCount - 1]))
        #if DEBUG
        let maxLatencyMs = 40.0
        #else
        let maxLatencyMs = ProcessInfo.processInfo.environment["CI"] != nil ? 5.0 : 2.0
        #endif
        #expect(calMs < maxLatencyMs && appMs < maxLatencyMs)
    }
}
