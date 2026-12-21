import Foundation
import Testing
@testable import ScoutCore

private struct MockFileContentSearchSource: SearchSource {
    let sourceID: String = "mock-file-content"
    let item: IndexedItem
    let snippet: String
    let score: Double

    func search(query: ParsedQuery, limit: Int) async -> [SearchMatch] {
        guard limit > 0, query.lowercase.contains("approved") else { return [] }
        return [
            SearchMatch(
                id: "content:\(item.path)",
                item: item,
                score: score,
                lexicalScore: score,
                snippet: snippet,
                matchSource: .fileContent
            ),
        ]
    }
}

@Suite("VectorIndex, Embedder, APFSCrawler, and SearchEngine")
struct VectorAndEngineTests {
    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("scout-engine-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeDeterministicUnitVector(dimension: Int, seed: UInt64) -> [Float] {
        var state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
        var values = [Float](repeating: 0, count: dimension)
        var sumSq: Float = 0
        for i in 0..<dimension {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            let unit = Float(Int64(bitPattern: state) % 10_000) / 10_000.0
            values[i] = unit
            sumSq += unit * unit
        }
        let norm = max(sumSq.squareRoot(), 1e-6)
        return values.map { $0 / norm }
    }

    @Test("HybridWordEmbedder outputs 368-dim unit vectors with semantic and OOV ngram ordering")
    func hybridWordEmbedderProperties() throws {
        let embedder = HybridWordEmbedder()
        #expect(embedder.dimension == 368)

        let budget = try #require(embedder.embed(text: "budget"))
        let expenses = try #require(embedder.embed(text: "expenses_2025.xlsx"))
        let cat = try #require(embedder.embed(text: "cat_wallpaper.png"))

        #expect(budget.count == 368)
        let norm = budget.reduce(Float(0)) { $0 + $1 * $1 }.squareRoot()
        #expect(abs(norm - 1.0) < 1e-3)

        let budgetExpensesSim = VectorIndex.cosineSimilarity(budget, expenses)
        let budgetCatSim = VectorIndex.cosineSimilarity(budget, cat)
        #expect(budgetExpensesSim > budgetCatSim)

        let typoK8s = try #require(embedder.embed(text: "kubernets"))
        let k8sDeploy = try #require(embedder.embed(text: "kubernetes_deploy.yaml"))
        let pasta = try #require(embedder.embed(text: "recipe_pasta.txt"))
        let k8sSim = VectorIndex.cosineSimilarity(typoK8s, k8sDeploy)
        let pastaSim = VectorIndex.cosineSimilarity(typoK8s, pasta)
        #expect(k8sSim > pastaSim)
    }

    @Test("VectorIndex cblas_sgemv matches cosineSimilarity, handles swap-with-last removal, and filters top-K")
    func vectorIndexOperations() {
        let dim = 368
        let index = VectorIndex(dimension: dim)

        let entries: [(itemID: Int64, vector: [Float])] = (1...20).map { id in
            (itemID: Int64(id), vector: makeDeterministicUnitVector(dimension: dim, seed: UInt64(id * 97)))
        }
        index.rebuild(entries: entries)
        #expect(index.count == 20)

        let query = entries[4].vector
        let allHits = index.search(queryVector: query, topK: 20, minSimilarity: -1.0)
        #expect(allHits.count == 20)

        // Verify cblas_sgemv scores match VectorIndex.cosineSimilarity within 1e-4 and are strictly descending.
        let vectorByID = Dictionary(uniqueKeysWithValues: entries.map { ($0.itemID, $0.vector) })
        for i in allHits.indices {
            let expected = VectorIndex.cosineSimilarity(query, vectorByID[allHits[i].itemID]!)
            #expect(abs(allHits[i].similarity - expected) < 1e-4)
            if i > 0 {
                #expect(allHits[i - 1].similarity >= allHits[i].similarity)
            }
        }
        #expect(allHits[0].itemID == 5)

        // Remove middle entry (swap-with-last compaction) and verify remaining rows remain intact.
        index.remove(itemID: 5)
        #expect(index.count == 19)
        let afterRemove = index.search(queryVector: query, topK: 20, minSimilarity: -1.0)
        #expect(afterRemove.count == 19)
        #expect(!afterRemove.contains { $0.itemID == 5 })
        #expect(afterRemove.contains { $0.itemID == 20 }) // Previously last row survived swap.
        for hit in afterRemove {
            let expected = VectorIndex.cosineSimilarity(query, vectorByID[hit.itemID]!)
            #expect(abs(hit.similarity - expected) < 1e-4)
        }

        // Verify minSimilarity cutoff and top-K limit.
        let lastQuery = entries[19].vector
        let cutoffHits = index.search(queryVector: lastQuery, topK: 5, minSimilarity: 0.99)
        #expect(cutoffHits.count == 1)
        #expect(cutoffHits[0].itemID == 20)
    }

    @Test("APFSCrawler indexes .app bundles as opaque applications and skips .git and node_modules")
    func apfsCrawlerBundleAndExclusions() throws {
        let tempRoot = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let fm = FileManager.default
        let appExecDir = tempRoot.appendingPathComponent("Demo.app/Contents/MacOS", isDirectory: true)
        let gitDir = tempRoot.appendingPathComponent(".git", isDirectory: true)
        let nodePkgDir = tempRoot.appendingPathComponent("node_modules/pkg", isDirectory: true)
        let docsDir = tempRoot.appendingPathComponent("Docs", isDirectory: true)

        try fm.createDirectory(at: appExecDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: gitDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: nodePkgDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: docsDir, withIntermediateDirectories: true)

        try Data("bin".utf8).write(to: appExecDir.appendingPathComponent("Demo"))
        try Data("[core]".utf8).write(to: gitDir.appendingPathComponent("config"))
        try Data("module.exports = {}".utf8).write(to: nodePkgDir.appendingPathComponent("index.js"))
        try Data("hello".utf8).write(to: docsDir.appendingPathComponent("notes.txt"))

        let config = SearchConfig(
            roots: [tempRoot.path],
            excludedDirectoryNames: [".git", "node_modules"],
            excludedPathPrefixes: [],
            databasePath: ":memory:",
            maxDepth: 6,
            maxIndexedItems: 1_000,
            enableVectorSearch: false
        )

        let result = APFSCrawler(config: config).crawl()
        let demoApp = try #require(result.items.first { $0.path.hasSuffix("/Demo.app") })
        #expect(demoApp.kind == .application)
        #expect(demoApp.name == "Demo")
        #expect(demoApp.ext == "app")

        #expect(!result.items.contains { $0.path.contains("/Demo.app/Contents") })
        #expect(!result.items.contains { $0.path.contains("/.git") })
        #expect(!result.items.contains { $0.path.contains("/node_modules") })
        #expect(result.items.contains { $0.path.hasSuffix("/Docs/notes.txt") && $0.kind == .file })
    }

    @Test("SearchEngine end-to-end supports lexical, typo, semantic, frecency, and custom SearchSource")
    func searchEngineEndToEnd() async throws {
        let config = SearchConfig(
            roots: [],
            excludedDirectoryNames: [],
            excludedPathPrefixes: [],
            databasePath: ":memory:",
            maxDepth: 1,
            maxIndexedItems: 1_000,
            enableVectorSearch: true
        )
        let engine = try SearchEngine(config: config)
        defer { engine.stop() }

        let items = [
            IndexedItem(id: 0, path: "/Applications/Firefox.app", name: "Firefox", kind: .application),
            IndexedItem(id: 0, path: "/Users/test/Finance/Q4_Budget_2025.xlsx", kind: .file),
            IndexedItem(id: 0, path: "/Users/test/Docs/alpha_notes.txt", kind: .file),
            IndexedItem(id: 0, path: "/Users/test/Docs/alpha_report.txt", kind: .file),
            IndexedItem(id: 0, path: "/Users/test/Media/cat_wallpaper.png", kind: .file),
        ]
        try engine.indexItemsImmediately(items, embedSynchronously: true)

        // Lexical search.
        let lexicalResp = await engine.search("Firefox", limit: 10)
        #expect(lexicalResp.matches.first?.item.name == "Firefox")
        #expect(lexicalResp.matches.first?.matchSource == .application)

        // Typo search.
        let typoResp = await engine.search("fierfox", limit: 10)
        #expect(typoResp.matches.first?.item.name == "Firefox")

        // Semantic search ("finances" surfaces "Q4_Budget_2025.xlsx" as semanticFilename).
        let semanticResp = await engine.search("finances", limit: 10)
        let budgetMatch = try #require(
            semanticResp.matches.first { $0.item.name == "Q4_Budget_2025.xlsx" }
        )
        #expect(budgetMatch.matchSource == .semanticFilename)
        #expect(budgetMatch.semanticScore > 0)

        // Frecency promotion after recordSelection.
        let beforeFrecency = await engine.search("alpha", limit: 10)
        let initiallySecond = try #require(beforeFrecency.matches.last?.item)
        let initiallyFirst = try #require(beforeFrecency.matches.first?.item)
        #expect(initiallySecond.path != initiallyFirst.path)

        for _ in 0..<3 {
            engine.recordSelection(query: "alpha", item: initiallySecond)
        }
        let afterFrecency = await engine.search("alpha", limit: 10)
        #expect(afterFrecency.matches.first?.item.path == initiallySecond.path)

        // Extensibility: register custom file-content SearchSource.
        let contentItem = IndexedItem(id: 999, path: "/Users/test/Docs/alpha_report.txt", kind: .file)
        let mockSource = MockFileContentSearchSource(
            item: contentItem,
            snippet: "The Q4 proposal was approved on Monday.",
            score: 480
        )
        engine.registerSource(mockSource)

        let contentResp = await engine.search("approved", limit: 10)
        let contentMatch = try #require(contentResp.matches.first { $0.matchSource == .fileContent })
        #expect(contentMatch.item.path == contentItem.path)
        #expect(contentMatch.snippet == "The Q4 proposal was approved on Monday.")
    }

    @Test("SearchEngine searches 10,000 indexed items with vectors under 50 ms")
    func searchEngineScaleAndLatency() async throws {
        let config = SearchConfig(
            roots: [],
            excludedDirectoryNames: [],
            excludedPathPrefixes: [],
            databasePath: ":memory:",
            maxDepth: 1,
            maxIndexedItems: 20_000,
            enableVectorSearch: true
        )
        let engine = try SearchEngine(config: config)
        defer { engine.stop() }

        let domains = ["Engineering", "Finance", "Design", "Operations", "Legal", "Marketing"]
        let stems = [
            "report", "summary", "roadmap", "notes", "invoice",
            "proposal", "archive", "meeting", "draft", "review",
            "ledger", "forecast", "metrics", "plan", "schedule",
        ]
        let exts = ["pdf", "xlsx", "md", "txt", "docx", "yaml"]

        var items: [IndexedItem] = []
        items.reserveCapacity(10_000)
        for i in 0..<10_000 {
            let domain = domains[i % domains.count]
            let stem = (i % 500 == 0) ? "budget" : stems[(i / domains.count) % stems.count]
            let ext = exts[i % exts.count]
            let path = "/Users/test/\(domain)/item_\(i)_\(stem).\(ext)"
            items.append(
                IndexedItem(
                    id: 0,
                    path: path,
                    kind: (i % 100 == 0) ? .application : .file,
                    modifiedAt: 1_700_000_000 + Double(i),
                    size: Int64(1024 + i)
                )
            )
        }

        try engine.indexItemsImmediately(items, embedSynchronously: true)
        #expect(engine.trigramIndex.count == 10_000)
        #expect(engine.vectorIndex.count == 10_000)

        // Warm up embedder query path once, then measure.
        _ = await engine.search("warmup", limit: 10)
        let response = await engine.search("budget", limit: 20)
        #expect(!response.matches.isEmpty)
        #expect(response.matches.count <= 20)
        #expect(response.elapsedMilliseconds < 50.0)
        print("BENCHMARK_10K_QUERY_MS=\(String(format: "%.3f", response.elapsedMilliseconds))")
    }

    @Test("VectorIndex multi-batch upsertBatch and removeBatch shrink keep cblas_sgemv search accurate")
    func vectorIndexMultiBatchAndShrink() {
        let dim = 368
        let batchCount = 20
        let batchSize = 128
        let total = batchCount * batchSize // 2,560 rows
        let index = VectorIndex(dimension: dim)

        var vectorByID: [Int64: [Float]] = [:]
        vectorByID.reserveCapacity(total)

        for batch in 0..<batchCount {
            var entries: [(itemID: Int64, vector: [Float])] = []
            entries.reserveCapacity(batchSize)
            for offset in 0..<batchSize {
                let id = Int64(batch * batchSize + offset + 1)
                let vector = makeDeterministicUnitVector(dimension: dim, seed: UInt64(id * 131 + 17))
                vectorByID[id] = vector
                entries.append((itemID: id, vector: vector))
            }
            index.upsertBatch(entries)
        }
        #expect(index.count == total)

        // Remove ~80% of rows in one batch to trigger swap-with-last compaction across the dense matrix.
        let removedIDs: [Int64] = (1...Int64(total)).filter { $0 % 5 != 0 }
        let removedSet = Set(removedIDs)
        index.removeBatch(removedIDs)

        let expectedRemaining = total - removedIDs.count // 512 rows
        #expect(index.count == expectedRemaining)

        let probeID: Int64 = 2500
        let query = vectorByID[probeID]!
        let hits = index.search(queryVector: query, topK: expectedRemaining, minSimilarity: -1.0)
        #expect(hits.count == expectedRemaining)
        #expect(hits[0].itemID == probeID)
        #expect(abs(hits[0].similarity - 1.0) < 1e-4)

        for i in hits.indices {
            #expect(!removedSet.contains(hits[i].itemID))
            let expected = VectorIndex.cosineSimilarity(query, vectorByID[hits[i].itemID]!)
            #expect(abs(hits[i].similarity - expected) < 1e-4)
            if i > 0 {
                #expect(hits[i - 1].similarity >= hits[i].similarity)
            }
        }
    }

    @Test("APFSCrawler skips directory named target while indexing regular file named target")
    func apfsCrawlerSkipsExcludedDirNameButIndexesFileWithSameName() throws {
        let tempRoot = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let fm = FileManager.default
        let targetDir = tempRoot.appendingPathComponent("rust-app/target/debug", isDirectory: true)
        let docsDir = tempRoot.appendingPathComponent("docs", isDirectory: true)
        try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: docsDir, withIntermediateDirectories: true)

        try Data("artifact".utf8).write(to: targetDir.appendingPathComponent("binary"))
        try Data("file named target".utf8).write(to: docsDir.appendingPathComponent("target"))

        let config = SearchConfig(
            roots: [tempRoot.path],
            excludedDirectoryNames: ["target"],
            excludedPathPrefixes: [],
            databasePath: ":memory:",
            maxDepth: 6,
            maxIndexedItems: 1_000,
            enableVectorSearch: false
        )

        let result = APFSCrawler(config: config).crawl()
        #expect(!result.items.contains { $0.path.contains("/rust-app/target") })
        #expect(result.items.contains { $0.path.hasSuffix("/docs/target") && $0.kind == .file && $0.name == "target" })
    }
}
