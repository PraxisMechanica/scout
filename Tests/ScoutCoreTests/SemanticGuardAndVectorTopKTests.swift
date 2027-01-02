import Foundation
import Testing
@testable import ScoutCore

private struct Custom8DimEmbedder: TextEmbedder {
    let modelID = "custom-test-8d-v1"
    let dimension = 8
    func embed(text: String) -> [Float]? {
        let lower = text.lowercased()
        return (lower.contains("alpha") || lower.contains("omega")) ? [1, 0, 0, 0, 0, 0, 0, 0] : [0, 1, 0, 0, 0, 0, 0, 0]
    }
    func embed(weightedTerms: [(term: String, weight: Float)]) -> [Float]? { embed(text: weightedTerms.map(\.term).joined(separator: " ")) }
}

private struct FlakyEmbedder: TextEmbedder {
    enum Mode: Sendable { case nan, zero, wrongDim, hugeFinite }
    let modelID = "flaky-test-4d-v2"
    let dimension = 4
    let mode: Mode
    func embed(text: String) -> [Float]? {
        switch mode {
        case .nan: return [.nan, 0, 1, 0]
        case .zero: return [0, 0, 0, 0]
        case .wrongDim: return [1, 0]
        case .hugeFinite: return [1e20, 0, 0, 0]
        }
    }
    func embed(weightedTerms: [(term: String, weight: Float)]) -> [Float]? { embed(text: weightedTerms.map(\.term).joined(separator: " ")) }
}

private struct ForwardingHybridEmbedder: TextEmbedder {
    private let inner = HybridWordEmbedder()
    let modelID: String = "hybrid-nlword-300+ngram-64-v2"
    let dimension: Int = HybridWordEmbedder.totalDim
    func embed(text: String) -> [Float]? { inner.embed(text: text) }
    func embed(weightedTerms: [(term: String, weight: Float)]) -> [Float]? { inner.embed(weightedTerms: weightedTerms) }
}

private final class NoopWatcher: FileSystemWatcher {
    func start() -> Bool { true }
    func stop() {}
}

private struct NoopWatcherFactory: FileSystemWatcherFactory {
    func currentEventID() -> UInt64 { 42 }
    func makeWatcher(
        roots: [String], sinceEventID: UInt64?, latency: TimeInterval,
        onBatch: @escaping @Sendable (FileSystemBatch) -> Void
    ) -> any FileSystemWatcher { NoopWatcher() }
}

private struct StubCrawler: FileSystemCrawler {
    let items: [IndexedItem]
    func crawl(onProgress: (@Sendable (Int) -> Void)?, shouldCancel: (@Sendable () -> Bool)?) -> CrawlResult {
        CrawlResult(items: items, inaccessibleRoots: [], elapsedMilliseconds: 0)
    }
    func crawlDirectory(at path: String, maxDepth: Int?, shouldCancel: (@Sendable () -> Bool)?) -> [IndexedItem] { [] }
    func statItem(at path: String) -> IndexedItem? { items.first { $0.path == path } }
}

@Suite("Semantic Guard, Stem Check, Unicode N-grams, and Filtered Vector Top-K")
struct SemanticGuardAndVectorTopKTests {
    private func makeEngine(
        databasePath: String = ":memory:", embedder: any TextEmbedder = HybridWordEmbedder(),
        maxIndexedItems: Int = 20_000, enableVectorSearch: Bool = true,
        crawler: (any FileSystemCrawler)? = nil, watcherFactory: any FileSystemWatcherFactory = FSEventsWatcherFactory()
    ) throws -> SearchEngine {
        try SearchEngine(
            config: SearchConfig(roots: ["/Users/test"], excludedDirectoryNames: [], excludedPathPrefixes: [],
                                 databasePath: databasePath, maxDepth: 6, maxIndexedItems: maxIndexedItems,
                                 enableVectorSearch: enableVectorSearch),
            embedder: embedder, crawler: crawler, watcherFactory: watcherFactory
        )
    }

    private func waitUntilEmbedded(_ engine: SearchEngine, expected: Int) async throws {
        for _ in 0..<1000 {
            if engine.vectorIndex.count == expected,
               let id = try? engine.database.getMeta("embedder_id"),
               id == engine.embedder.modelID { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("scout-oov-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - 1. Per-token OOV semantic guard

    @Test("Mixed queries enforce per-token OOV and numeric/date stem matching")
    func perTokenOOVSemanticGuard() async throws {
        let engine = try makeEngine()
        defer { engine.stop() }

        let items = [
            IndexedItem(id: 1, path: "/Users/test/Billing/invoice_1583.pdf", kind: .file),
            IndexedItem(id: 2, path: "/Users/test/Billing/invoice_99999999.pdf", kind: .file),
            IndexedItem(id: 3, path: "/report/174.pdf", kind: .file),
            IndexedItem(id: 4, path: "/Users/test/Docs/report_booth_blueprint.pdf", kind: .file),
            IndexedItem(id: 5, path: "/Users/test/Docs/report_bluetooth_spec.pdf", kind: .file),
            IndexedItem(id: 6, path: "/Users/test/Billing/invoice_2026-11-2.pdf", kind: .file),
            IndexedItem(id: 7, path: "/Users/test/Billing/invoice_2026_1_12.pdf", kind: .file),
            IndexedItem(id: 8, path: "/Users/test/Billing/invoice_2026\u{2013}1\u{2013}12.pdf", kind: .file),
            IndexedItem(id: 9, path: "/Users/test/Finance/Budget_blue_tooth.pdf", kind: .file),
            IndexedItem(id: 10, path: "/Users/test/Finance/保密.pdf", kind: .file),
            IndexedItem(id: 11, path: "/Users/test/Finance/鿝天.pdf", kind: .file),
            IndexedItem(id: 12, path: "/Users/test/Finance/ﾒﾓ.pdf", kind: .file),
            IndexedItem(id: 13, path: "/Users/test/Finance/Q4_Budget_2025.xlsx", kind: .file),
            IndexedItem(id: 14, path: "/Users/test/Photos/2026-1-12.jpg", kind: .file),
            IndexedItem(id: 15, path: "/Users/test/Billing/invoice_café.pdf", kind: .file),
        ]
        try engine.indexItemsImmediately(items, embedSynchronously: true)

        // Exact & prefix filename searches must work with both vectors enabled and disabled (H1).
        let lexEngine = try makeEngine(enableVectorSearch: false)
        defer { lexEngine.stop() }
        try lexEngine.indexItemsImmediately(items, embedSynchronously: false)
        for q in ["Q4_Budget_2025.xlsx", "Q4_Bud", "invoice_1583.pdf"] {
            let expected = q == "Q4_Bud" ? "Q4_Budget_2025.xlsx" : q
            #expect((await lexEngine.search(q, limit: 10)).matches.contains { $0.item.name == expected })
            #expect((await engine.search(q, limit: 10)).matches.contains { $0.item.name == expected })
        }

        // Numeric OOV token rejects mismatched invoice number, accepts exact (including forwarding wrapper, M5).
        let numNames = Set((await engine.search("invoice 99999999", limit: 25)).matches.map(\.item.name))
        #expect(!numNames.contains("invoice_1583.pdf"))
        #expect(numNames.contains("invoice_99999999.pdf"))

        let wrapEngine = try makeEngine(embedder: ForwardingHybridEmbedder())
        defer { wrapEngine.stop() }
        try wrapEngine.indexItemsImmediately(items, embedSynchronously: true)
        let wrapNames = Set((await wrapEngine.search("invoice 99999999", limit: 25)).matches.map(\.item.name))
        #expect(!wrapNames.contains("invoice_1583.pdf"))
        #expect(wrapNames.contains("invoice_99999999.pdf"))

        // Mixed OOV word rejects parent-only numeric stem and scattered unrelated trigrams.
        let btPaths = Set((await engine.search("report bluetooth", limit: 25)).matches.map(\.item.path))
        #expect(!btPaths.contains("/report/174.pdf"))
        #expect(!btPaths.contains("/Users/test/Docs/report_booth_blueprint.pdf"))
        #expect(btPaths.contains("/Users/test/Docs/report_bluetooth_spec.pdf"))

        // Date component boundaries & alphabetic stem eligibility for mixed English + date queries (M4).
        let dateNames = Set((await engine.search("invoice 2026-1-12", limit: 25)).matches.map(\.item.name))
        #expect(!dateNames.contains("invoice_2026-11-2.pdf"))
        #expect(!dateNames.contains("2026-1-12.jpg"))
        #expect(dateNames.contains("invoice_2026_1_12.pdf"))
        #expect(dateNames.contains("invoice_2026\u{2013}1\u{2013}12.pdf"))

        // NFC & NFD query parity (H2): both reject unrelated invoices and match invoice_café.pdf.
        let nfcQuery = "invoice café"
        let nfdQuery = "invoice cafe\u{0301}"
        #expect(HybridWordEmbedder.profileQueryTokens(nfcQuery).map(\.term) == HybridWordEmbedder.profileQueryTokens(nfdQuery).map(\.term))
        let nfcPaths = (await engine.search(nfcQuery, limit: 25)).matches.map(\.item.path)
        let nfdPaths = (await engine.search(nfdQuery, limit: 25)).matches.map(\.item.path)
        #expect(nfcPaths == nfdPaths)
        #expect(nfcPaths.contains("/Users/test/Billing/invoice_café.pdf"))
        #expect(!nfcPaths.contains("/Users/test/Billing/invoice_1583.pdf"))

        // 1-edit compound typo, short CJK, and halfwidth Kana stem matches.
        #expect((await engine.search("finances blueyooth", limit: 25)).matches.contains { $0.item.name == "Budget_blue_tooth.pdf" })
        let cjkNames = Set((await engine.search("finances 保密", limit: 25)).matches.map(\.item.name))
        #expect(cjkNames.contains("保密.pdf") && !cjkNames.contains("鿝天.pdf"))
        #expect((await engine.search("finances ﾒﾓ", limit: 25)).matches.contains { $0.item.name == "ﾒﾓ.pdf" })
    }

    // MARK: - 2. Filename stem alphabetic check

    @Test("Alphabetic stem check inspects stem only and rejects numeric/punctuation/sound-mark stems")
    func stemOnlyAlphabeticCheck() async throws {
        #expect(PathTokenizer.filenameStem(name: "/report/174.pdf", ext: "pdf") == "174")
        #expect(PathTokenizer.filenameStem(name: "17431・.pdf", ext: "pdf") == "17431・")
        #expect(PathTokenizer.filenameStem(name: "17431ﾞ.pdf", ext: "pdf") == "17431ﾞ")
        #expect(PathTokenizer.filenameStem(name: "17431ﾟ.pdf", ext: "pdf") == "17431ﾟ")
        #expect(PathTokenizer.filenameStem(name: "Q4_Budget_2025.xlsx", ext: "xlsx") == "Q4_Budget_2025")
        for bad in ["174", "17431", "17431・", "・", "17431ﾞ", "17431ﾟ"] { #expect(!PathTokenizer.hasAlphabeticWordToken(bad)) }
        for good in ["Q4_Budget_2025", "保密", "ﾒﾓ"] { #expect(PathTokenizer.hasAlphabeticWordToken(good)) }

        let engine = try makeEngine()
        defer { engine.stop() }
        let items = [
            "/report/174.pdf", "/Users/test/Finance/17431", "/Users/test/Finance/174",
            "/Users/test/Finance/17431・.pdf", "/Users/test/Finance/・.pdf",
            "/Users/test/Finance/17431ﾞ.pdf", "/Users/test/Finance/17431ﾟ.pdf",
            "/Users/test/Finance/Q4_Budget_2025.xlsx",
        ].enumerated().map { IndexedItem(id: Int64($0.offset + 1), path: $0.element, kind: .file) }
        try engine.indexItemsImmediately(items, embedSynchronously: true)

        let paths = Set((await engine.search("finances", limit: 25)).matches.map(\.item.path))
        #expect(paths.contains("/Users/test/Finance/Q4_Budget_2025.xlsx"))
        for bad in items.dropLast() { #expect(!paths.contains(bad.path)) }
    }

    // MARK: - 3. Filter-aware exact vector top-K replenishment

    @Test("Inline eligibility predicate prevents 200 numeric distractors and folders from evicting valid matches")
    func filteredVectorTopKReplenishment() async throws {
        let engine = try makeEngine()
        defer { engine.stop() }

        var items: [IndexedItem] = []
        items.reserveCapacity(210)
        for i in 1...150 {
            items.append(IndexedItem(id: 0, path: "/Users/test/Finance/\(10_000 + i).pdf", kind: .file))
        }
        for i in 1...100 {
            items.append(IndexedItem(id: 0, path: "/Users/test/Finance/FinanceFolder\(i)", kind: .folder))
        }
        let targetPath = "/Users/test/Docs/Q4_Budget_2025.xlsx"
        items.append(IndexedItem(id: 0, path: targetPath, kind: .file))

        try engine.indexItemsImmediately(items, embedSynchronously: true)

        let fileResp = await engine.search("file:finances", limit: 10)
        #expect(
            fileResp.matches.contains { $0.item.path == targetPath },
            "Expected Q4_Budget_2025.xlsx to survive top-K replenishment past 200 distractors/folders"
        )
        #expect(!fileResp.matches.contains { $0.item.kind == .folder })
    }

    @Test("VectorIndex clamps similarities, breaks ties deterministically, and rejects overflowing slice bounds")
    func vectorIndexTieBreakAndOverflowSafety() {
        let dim = 368
        let index = VectorIndex(dimension: dim)

        var vec = [Float](repeating: 0, count: dim)
        vec[0] = 1.0
        var opp = [Float](repeating: 0, count: dim)
        opp[0] = -1.0

        index.rebuild(entries: [
            (itemID: 30, vector: vec),
            (itemID: 10, vector: vec),
            (itemID: 20, vector: vec),
            (itemID: 40, vector: opp),
            (itemID: 50, vector: opp),
        ])

        // Exact public 3-arg signature compatibility check.
        let top2 = index.search(queryVector: vec, topK: 2, minSimilarity: 0.5)
        #expect(top2.map(\.itemID) == [10, 20])
        #expect(top2.allSatisfy { $0.similarity <= 1.0 && $0.similarity >= -1.0 })

        // minSimilarity = -1.0 keeps opposite vectors clamped to -1.0 with deterministic ID ordering.
        let all = index.search(queryVector: vec, topK: 5, minSimilarity: -1.0)
        #expect(all.map(\.itemID) == [10, 20, 30, 40, 50])
        #expect(all[3].similarity == -1.0)
        #expect(all[4].similarity == -1.0)

        // Filtered overload skips ineligible IDs before filling topK.
        let filtered = index.search(queryVector: vec, topK: 2, minSimilarity: -1.0) { $0 != 10 && $0 != 20 }
        #expect(filtered.map(\.itemID) == [30, 40])

        // Clamped opposite-vector tie-break (L9): both search and searchNgramSlice return [1] at K=1, [1, 2] at K=2.
        let oppIndex = VectorIndex(dimension: dim)
        let posUniform = [Float](repeating: 1.0, count: dim)
        let negUniform = [Float](repeating: -1.0, count: dim)
        oppIndex.rebuild(entries: [(itemID: 2, vector: negUniform), (itemID: 1, vector: negUniform)])
        #expect(oppIndex.search(queryVector: posUniform, topK: 1, minSimilarity: -1.0).map(\.itemID) == [1])
        #expect(oppIndex.search(queryVector: posUniform, topK: 2, minSimilarity: -1.0).map(\.itemID) == [1, 2])
        #expect(oppIndex.searchNgramSlice(queryVector: posUniform, offset: 300, length: 64, topK: 1, minSimilarity: -1.0).map(\.itemID) == [1])
        #expect(oppIndex.searchNgramSlice(queryVector: posUniform, offset: 300, length: 64, topK: 2, minSimilarity: -1.0).map(\.itemID) == [1, 2])

        // Overflow-safe slice bounds.
        #expect(index.searchNgramSlice(queryVector: vec, offset: Int.max, length: 64, topK: 5).isEmpty)
        #expect(index.searchNgramSlice(queryVector: vec, offset: 300, length: Int.max, topK: 5).isEmpty)
        #expect(index.searchNgramSlice(queryVector: vec, offset: -1, length: 64, topK: 5).isEmpty)
        #expect(index.searchNgramSlice(queryVector: vec, offset: 300, length: 0, topK: 5).isEmpty)
        #expect(index.searchNgramSlice(queryVector: vec, offset: 300, length: -5, topK: 5).isEmpty)
    }

    // MARK: - 4. Unicode NFC normalization, character n-grams, CamelCase, and custom embedders

    @Test("Unicode character n-grams reject CJK byte-trigram and numeric prefix false positives with NFC/NFD parity")
    func unicodeCharacterNgramsAndNFCParity() throws {
        // CJK UTF-8 byte trigram collision regression (保密 vs 鿝天 share bytes [BF 9D E5]).
        #expect(!PathTokenizer.sharesCharacterNgram(query: "保密", name: "鿝天"))
        #expect(PathTokenizer.sharesCharacterNgram(query: "保密", name: "保密_notes"))

        // Numeric ID partial overlap regression (17431 vs 1749223 share "174").
        #expect(!PathTokenizer.sharesCharacterNgram(query: "17431", name: "1749223"))
        #expect(PathTokenizer.sharesCharacterNgram(query: "17431", name: "item_17431"))

        // NFC vs NFD parity in tokenizer, n-gram check, and embedder.
        let nfc = "café"
        let nfd = "cafe\u{0301}"
        #expect(PathTokenizer.tokenize(nfc) == PathTokenizer.tokenize(nfd))
        #expect(PathTokenizer.sharesCharacterNgram(query: nfd, name: nfc))
        #expect(PathTokenizer.sharesCharacterNgram(query: nfc, name: nfd))

        let embedder = HybridWordEmbedder()
        let vNFC = try #require(embedder.embed(text: nfc))
        let vNFD = try #require(embedder.embed(text: nfd))
        let sim = VectorIndex.cosineSimilarity(vNFC, vNFD)
        #expect(abs(sim - 1.0) < 1e-5)

        // CJK scalar n-grams keep 保密 and 鿝天 disjoint inside HybridWordEmbedder too.
        let vSecret = try #require(embedder.embed(text: "保密"))
        let vOther = try #require(embedder.embed(text: "鿝天"))
        #expect(VectorIndex.cosineSimilarity(vSecret, vOther) < 0.35)
    }

    @Test("CamelCase splitting retrieves semantic targets and non-hybrid custom embedders stay safe")
    func camelCaseAndNonHybridEmbedder() async throws {
        // CamelCase splitting before lowercasing: travelExpenses -> ["travel", "expenses"].
        #expect(PathTokenizer.tokenize("travelExpenses") == ["travel", "expenses"])

        let hybridEngine = try makeEngine()
        defer { hybridEngine.stop() }
        try hybridEngine.indexItemsImmediately([
            IndexedItem(id: 1, path: "/Users/test/Finance/Flight_Expenses_2025.xlsx", kind: .file),
            IndexedItem(id: 2, path: "/Users/test/Media/cat_wallpaper.png", kind: .file),
        ], embedSynchronously: true)

        let travelResp = await hybridEngine.search("travelExpenses", limit: 10)
        #expect(travelResp.matches.contains { $0.item.name == "Flight_Expenses_2025.xlsx" })

        // Non-hybrid 8-dim custom embedder must work without assuming 364/368-dim layout.
        let customEngine = try makeEngine(embedder: Custom8DimEmbedder())
        defer { customEngine.stop() }
        try customEngine.indexItemsImmediately([
            IndexedItem(id: 1, path: "/Users/test/Docs/alpha_target.txt", kind: .file),
            IndexedItem(id: 2, path: "/Users/test/Docs/beta_other.txt", kind: .file),
        ], embedSynchronously: true)

        let customResp = await customEngine.search("omega", limit: 10)
        #expect(customResp.matches.contains { $0.item.name == "alpha_target.txt" })
        #expect(!customResp.matches.contains { $0.item.name == "beta_other.txt" })
    }

    // MARK: - 5. Hybrid n-gram slice reach and v1 -> v2 migration with valid-vector gating

    @Test("Hybrid n-gram slice retrieves OOV compound target where full-vector cosine alone falls below threshold")
    func hybridNgramSliceReach() async throws {
        let embedder = HybridWordEmbedder()
        let engine = try makeEngine(embedder: embedder)
        defer { engine.stop() }

        let target = IndexedItem(id: 1, path: "/Users/test/Infra/Zylophonk_Deployment.yaml", kind: .file)
        let items = [
            target,
            IndexedItem(id: 2, path: "/Users/test/Finance/Q4_Budget_2025.xlsx", kind: .file),
            IndexedItem(id: 3, path: "/Users/test/Media/recipe_pasta.txt", kind: .file),
        ]
        try engine.indexItemsImmediately(items, embedSynchronously: true)

        let query = "banana zylophonk"
        let qVec = try #require(embedder.embed(text: query))
        // Prove full-vector cosine alone fails threshold for the target while n-gram slice succeeds (M7).
        #expect(!engine.vectorIndex.search(queryVector: qVec, topK: 10, minSimilarity: 0.36).contains { $0.itemID == 1 })
        let sliceHits = engine.vectorIndex.searchNgramSlice(
            queryVector: qVec, offset: HybridWordEmbedder.ngramOffset,
            length: HybridWordEmbedder.ngramDim, topK: 10, minSimilarity: 0.36
        )
        #expect(sliceHits.contains { $0.itemID == 1 })

        let resp = await engine.search(query, limit: 10)
        let hit = try #require(resp.matches.first { $0.item.name == "Zylophonk_Deployment.yaml" })
        #expect(hit.lexicalScore == 0)
        #expect(hit.semanticScore > 0)
    }

    @Test("HybridWordEmbedder v2 migration and corrupt cached v2 vector repair run through engine.start()")
    func modelIDBumpAndVectorValidation() async throws {
        let embedder = HybridWordEmbedder()
        #expect(embedder.modelID == "hybrid-nlword-300+ngram-64-v2")

        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let dbPath = tempDir.appendingPathComponent("migration.sqlite3").path
        let budgetItem = IndexedItem(path: "/Users/test/Finance/Q4_Budget_2025.xlsx", kind: .file)
        let savedID: Int64

        // Seed DB with v1 model metadata, items, and frecency.
        do {
            let db = try IndexDatabase(path: dbPath)
            let saved = try db.upsertItems([budgetItem])
            savedID = saved[0].id
            let v1Vec = [Float](repeating: 0.05, count: HybridWordEmbedder.totalDim)
            try db.upsertVectors([(itemID: savedID, vector: v1Vec)], modelID: "hybrid-nlword-300+ngram-64-v1")
            try db.setMeta("embedder_id", value: "hybrid-nlword-300+ngram-64-v1")
            try db.recordSelection(queryPrefix: "bud", itemPath: saved[0].path, now: 1_700_000_000)
        }

        // Start v2 engine and verify migration re-embeds, preserves frecency, and advances embedder_id (M6).
        let engine = try makeEngine(
            databasePath: dbPath, embedder: embedder,
            crawler: StubCrawler(items: [budgetItem]), watcherFactory: NoopWatcherFactory()
        )
        await engine.start()
        try await waitUntilEmbedded(engine, expected: 1)
        #expect(engine.vectorIndex.count == 1)
        #expect(try engine.database.getMeta("embedder_id") == embedder.modelID)
        #expect((try engine.database.loadFrecencyScores(queryPrefix: "bud", now: 1_700_000_000)["/Users/test/Finance/Q4_Budget_2025.xlsx"] ?? 0) > 1.0)
        #expect((await engine.search("finances", limit: 5)).matches.contains { $0.item.name == "Q4_Budget_2025.xlsx" })
        let migratedID = try engine.database.loadAllItems()[0].id
        engine.stop()

        // Corrupt cached v2 rows (zero and wrong-dim) and verify warm start() repairs both (M6).
        do {
            let db = try IndexDatabase(path: dbPath)
            let zeroItem = try db.upsertItems([IndexedItem(path: "/Users/test/Finance/Annual_Report.pdf", kind: .file)])[0]
            try db.upsertVectors([
                (itemID: migratedID, vector: [Float](repeating: 0, count: HybridWordEmbedder.totalDim)),
                (itemID: zeroItem.id, vector: [1, 0]),
            ], modelID: embedder.modelID)
        }
        let repaired = try makeEngine(
            databasePath: dbPath, embedder: embedder,
            crawler: StubCrawler(items: [budgetItem, IndexedItem(path: "/Users/test/Finance/Annual_Report.pdf", kind: .file)]),
            watcherFactory: NoopWatcherFactory()
        )
        defer { repaired.stop() }
        await repaired.start()
        try await waitUntilEmbedded(repaired, expected: 2)
        #expect(repaired.vectorIndex.count == 2)
        #expect((await repaired.search("finances", limit: 5)).matches.contains { $0.item.name == "Q4_Budget_2025.xlsx" })

        // Validate vector gating helper: rejects NaN, inf, zero, wrong dim; normalizes huge finite vectors.
        #expect(SearchEngine.validatedNormalizedVector([.nan, 0, 1, 0], expectedDimension: 4) == nil)
        #expect(SearchEngine.validatedNormalizedVector([.infinity, 0, 1, 0], expectedDimension: 4) == nil)
        #expect(SearchEngine.validatedNormalizedVector([0, 0, 0, 0], expectedDimension: 4) == nil)
        #expect(SearchEngine.validatedNormalizedVector([1, 0], expectedDimension: 4) == nil)
        let huge = try #require(SearchEngine.validatedNormalizedVector([1e20, 0, 0, 0], expectedDimension: 4))
        #expect(abs(huge[0] - 1.0) < 1e-6)

        for badMode in [FlakyEmbedder.Mode.nan, .zero, .wrongDim] {
            let badEngine = try makeEngine(embedder: FlakyEmbedder(mode: badMode))
            defer { badEngine.stop() }
            try badEngine.indexItemsImmediately([IndexedItem(id: 0, path: "/Users/test/Docs/sample.txt", kind: .file)], embedSynchronously: true)
            #expect(badEngine.vectorIndex.count == 0)
            #expect(try badEngine.database.getMeta("embedder_id") == nil)
        }

        // Huge finite embeddings normalize cleanly for both indexing AND query retrieval (L10).
        let hugeEngine = try makeEngine(embedder: FlakyEmbedder(mode: .hugeFinite))
        defer { hugeEngine.stop() }
        try hugeEngine.indexItemsImmediately([IndexedItem(id: 0, path: "/Users/test/Docs/huge.txt", kind: .file)], embedSynchronously: true)
        #expect(hugeEngine.vectorIndex.count == 1)
        #expect(try hugeEngine.database.getMeta("embedder_id") == "flaky-test-4d-v2")
        #expect((await hugeEngine.search("huge", limit: 5)).matches.contains { $0.item.name == "huge.txt" })
        #expect(hugeEngine.vectorIndex.search(queryVector: [1e20, 0, 0, 0], topK: 1, minSimilarity: 0.9).count == 1)
    }

    // MARK: - 6. 10,000-item mixed-query latency

    @Test("10,000-item mixed-query latency stays under 2.0 ms in release")
    func tenThousandMixedQueryLatency() async throws {
        let engine = try makeEngine(maxIndexedItems: 20_000)
        defer { engine.stop() }

        var items: [IndexedItem] = (0..<10_000).map { i in
            let path: String
            switch i % 4 {
            case 0: path = "/Users/test/Billing/invoice_blue_\(i).pdf"
            case 1: path = "/Users/test/Billing/invoice_bullet_\(i).pdf"
            case 2: path = "/Users/test/Billing/invoice_\(1000 + i).pdf"
            default: path = (i % 500 == 3) ? "/Users/test/Finance/budget_\(i).xlsx" : "/Users/test/Docs/report_\(i).md"
            }
            return IndexedItem(id: 0, path: path, kind: .file)
        }
        items[0] = IndexedItem(id: 0, path: "/Users/test/Billing/invoice_bluetooth_2026.pdf", kind: .file)
        items[1] = IndexedItem(id: 0, path: "/Users/test/Billing/invoice_2026-01-01.pdf", kind: .file)
        items[2] = IndexedItem(id: 0, path: "/Users/test/Finance/保密.pdf", kind: .file)
        items[3] = IndexedItem(id: 0, path: "/Users/test/Finance/ﾒﾓ.pdf", kind: .file)
        items[4] = IndexedItem(id: 0, path: "/Users/test/Billing/invoice_Müller.pdf", kind: .file)
        try engine.indexItemsImmediately(items, embedSynchronously: true)
        #expect(engine.trigramIndex.count == 10_000 && engine.vectorIndex.count == 10_000)

        let queries = [
            "invoice bluetooth", "invoice 2026-01-01", "invoice bluetoo",
            "invoice_blue_100", "invoice_bullet_101",
            "finances 保密", "finances ﾒﾓ", "invoice Müller", "budget",
        ]
        for q in queries { _ = await engine.search(q, limit: 20) }

        #if DEBUG
        let maxLatencyMs = 250.0
        #else
        let maxLatencyMs = ProcessInfo.processInfo.environment["CI"] != nil ? 5.0 : 2.0
        #endif
        let sampleCount = 9
        for q in queries {
            var samples: [Double] = []
            samples.reserveCapacity(sampleCount)
            var lastMatchCount = 0
            for _ in 0..<sampleCount {
                let resp = await engine.search(q, limit: 20)
                samples.append(resp.elapsedMilliseconds)
                lastMatchCount = resp.matches.count
            }
            samples.sort()
            let medianMs = samples[sampleCount / 2]
            let p90Ms = samples[Int(Double(sampleCount - 1) * 0.9)]
            let maxMs = samples[sampleCount - 1]
            print("MIXED_10K_QUERY[\(q)] median=\(String(format: "%.3f", medianMs))ms p90=\(String(format: "%.3f", p90Ms))ms max=\(String(format: "%.3f", maxMs))ms matches=\(lastMatchCount)")
            #expect(medianMs < maxLatencyMs, "Query '\(q)' median took \(medianMs)ms (p90 \(p90Ms)ms, max \(maxMs)ms, limit \(maxLatencyMs)ms)")
        }
    }

    @Test("HybridWordEmbedder OOV semantic guard eliminates hash collisions while preserving real semantic and typo matches")
    func oovSemanticCollisionRegression() async throws {
        let embedder = HybridWordEmbedder()
        let config = SearchConfig(
            roots: ["/Users/test"],
            excludedDirectoryNames: [],
            excludedPathPrefixes: [],
            databasePath: ":memory:",
            maxDepth: 6,
            maxIndexedItems: 100,
            enableVectorSearch: true
        )
        let engine = try SearchEngine(config: config, embedder: embedder)

        let items = [
            IndexedItem(
                id: 1,
                path: "/System/Applications/Utilities/Bluetooth File Exchange.app",
                kind: .application
            ),
            IndexedItem(
                id: 2,
                path: "/Users/test/pgdata/base/16384/17431",
                kind: .file
            ),
            IndexedItem(
                id: 3,
                path: "/Users/test/pgdata/base/1/174",
                kind: .file
            ),
            IndexedItem(
                id: 4,
                path: "/Users/test/project/src",
                kind: .folder
            ),
            IndexedItem(
                id: 5,
                path: "/Users/test/cli/auth_minimax.py",
                kind: .file
            ),
            IndexedItem(
                id: 6,
                path: "/Users/test/Finance/Q4_Budget_2025.xlsx",
                kind: .file
            ),
            IndexedItem(
                id: 7,
                path: "/Users/test/infra/kubernetes_deploy.yaml",
                kind: .file
            ),
        ]

        try engine.indexItemsImmediately(items, embedSynchronously: true)

        // 1. OOV query "bluetooth": Bluetooth File Exchange matches; bogus semantic hash collisions do not.
        let bluetoothResponse = await engine.search("bluetooth", limit: 25)
        let bluetoothNames = Set(bluetoothResponse.matches.map(\.item.name))
        #expect(bluetoothNames.contains("Bluetooth File Exchange.app"))
        #expect(!bluetoothNames.contains("17431"))
        #expect(!bluetoothNames.contains("174"))
        #expect(!bluetoothNames.contains("src"))
        #expect(!bluetoothNames.contains("auth_minimax.py"))

        // Verify hasSemanticSignal distinguishes in-vocab vs OOV queries cleanly.
        let financeVec = try #require(embedder.embed(text: "finances"))
        let bluetoothVec = try #require(embedder.embed(text: "bluetooth"))
        #expect(HybridWordEmbedder.hasSemanticSignal(in: financeVec))
        #expect(!HybridWordEmbedder.hasSemanticSignal(in: bluetoothVec))

        // 2. In-vocabulary semantic query "finances": Q4_Budget_2025.xlsx still surfaces semantically.
        let financeResponse = await engine.search("finances", limit: 25)
        let budgetMatch = financeResponse.matches.first { $0.item.name == "Q4_Budget_2025.xlsx" }
        #expect(budgetMatch != nil)
        #expect(budgetMatch?.matchSource == .semanticFilename)
        let financeNames = Set(financeResponse.matches.map(\.item.name))
        #expect(!financeNames.contains("17431"))
        #expect(!financeNames.contains("174"))

        // 3. OOV typo query "kubernets": kubernetes_deploy.yaml still matches.
        let k8sResponse = await engine.search("kubernets", limit: 25)
        #expect(k8sResponse.matches.contains { $0.item.name == "kubernetes_deploy.yaml" })
    }
}
