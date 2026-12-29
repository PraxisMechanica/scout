import CoreServices
import Foundation
import Testing
@testable import ScoutCore

private final class StubMetadataItem: NSMetadataItem, @unchecked Sendable {
    private let values: [String: Any]

    init(attributes: [String: Any]) {
        self.values = attributes
        super.init()
    }

    override func value(forAttribute key: String) -> Any? {
        values[key]
    }
}

private final class StubMetadataQuery: NSMetadataQuery, @unchecked Sendable {
    private let items: [StubMetadataItem]
    private let relevanceByIndex: [Int: Double]
    private let startResult: Bool
    private(set) var startCalled = false
    private(set) var stopCalled = false

    init(
        items: [StubMetadataItem],
        relevanceByIndex: [Int: Double] = [:],
        startResult: Bool = false
    ) {
        self.items = items
        self.relevanceByIndex = relevanceByIndex
        self.startResult = startResult
        super.init()
    }

    override var resultCount: Int {
        items.count
    }

    override func result(at idx: Int) -> Any {
        items[idx]
    }

    override func value(ofAttribute attrName: String, forResultAt idx: Int) -> Any? {
        if attrName == NSMetadataQueryResultContentRelevanceAttribute {
            return relevanceByIndex[idx].map(NSNumber.init(value:))
        }
        return items[idx].value(forAttribute: attrName)
    }

    override func disableUpdates() {}
    override func enableUpdates() {}

    override func start() -> Bool {
        startCalled = true
        return startResult
    }

    override func stop() {
        stopCalled = true
    }
}

private struct StubStatusSpotlightBackend: SpotlightMetadataBackend {
    let response: SpotlightSearchResponse

    func search(query: ParsedQuery, limit: Int) async -> [SearchMatch] {
        response.matches
    }

    func searchWithStatus(query: ParsedQuery, limit: Int) async -> SpotlightSearchResponse {
        response
    }
}

@Suite("Spotlight Noise Filtering, Relevance Ranking, and OOV Semantic Guard")
struct SpotlightRelevanceAndOOVTests {
    @Test("NSMetadataSpotlightBackend.isNoisePath anchors Library exclusions to actual roots and keeps user-facing subtrees")
    func spotlightNoisePathFiltering() {
        let syntheticHome = "/Users/test"
        let excludedPaths = [
            "/Users/test/Library/Application Support/CrashReporter/Intervals.plist",
            "/Users/test/Library/Application Support/CrashReporter/Intervals_123.plist",
            "/Users/test/Library/Application Support/BraveSoftware/list.txt",
            "/Users/test/Library/Application Support/BraveSoftware/Brave-Browser/Default/list.txt",
            "/Users/test/Library/Caches/com.apple.Safari/Cache.db",
            "/Users/test/Library/Containers/com.apple.Notes/Data/notes.db",
            "/Users/test/Library/Logs/DiagnosticReports/app.ips",
            "/Users/test/Library/Preferences/com.apple.finder.plist",
            "/System/Library/CoreServices/Finder.app",
            "/Library/Preferences/SystemConfiguration/preferences.plist",
            "/Users/test/repo/.git/config",
            "/Users/test/app/.venv/lib/foo.py",
            "/Users/test/web/node_modules/pkg/index.js",
            "/Users/test/project/__pycache__/module.cpython-312.pyc",
            "/Users/test/rust/target/debug/scout",
            "/Users/test/rust/target/release/scout",
        ]
        for path in excludedPaths {
            #expect(
                NSMetadataSpotlightBackend.isNoisePath(path, homeDirectory: syntheticHome),
                "Expected noise path to be excluded: \(path)"
            )
        }

        let keptPaths = [
            "/Users/test/Code/Library/privacy.md",
            "/Users/test/Library/Metadata/Safari/Bookmarks/Privacy.webbookmark",
            "/Users/test/Library/Mail/V10/Message.emlx",
            "/Users/test/Library/Mobile Documents/com~apple~CloudDocs/Budget.xlsx",
            "/Users/test/Library/CloudStorage/GoogleDrive/Plan.pdf",
            "/Users/test/.zshrc",
            "/Users/test/Code/privacy-and-operational-controls.md",
            "/Applications/Safari.app",
        ]
        for path in keptPaths {
            #expect(
                !NSMetadataSpotlightBackend.isNoisePath(path, homeDirectory: syntheticHome),
                "Expected user-facing path to be kept: \(path)"
            )
        }
    }

    @Test("rankSpotlightCandidates strictly orders equal-lexical candidates by content relevance")
    func spotlightEqualLexicalRelevanceOrdering() {
        let syntheticHome = "/Users/test"
        let sharedTimestamp: TimeInterval = 1_750_000_000
        let candidates = [
            SpotlightCandidate(
                path: "/Users/test/Code/report_a.md",
                displayName: "report_a.md",
                kind: .file,
                modifiedAt: sharedTimestamp,
                kindLabel: "Markdown",
                contentRelevance: 0.10
            ),
            SpotlightCandidate(
                path: "/Users/test/Code/report_b.md",
                displayName: "report_b.md",
                kind: .file,
                modifiedAt: sharedTimestamp,
                kindLabel: "Markdown",
                contentRelevance: 0.95
            ),
        ]

        let results = NSMetadataSpotlightBackend.rankSpotlightCandidates(
            candidates,
            query: ParsedQuery("report"),
            limit: 10,
            homeDirectory: syntheticHome,
            now: sharedTimestamp + 3_600
        )

        // With relevance zeroed, alphabetical tie-breaking puts report_a.md first and fails this test.
        #expect(results.map(\.item.name) == ["report_b.md", "report_a.md"])
        #expect(results[0].lexicalScore == results[1].lexicalScore)
        #expect(results[0].score > results[1].score)
    }

    @Test("rankSpotlightCandidates strips noise and ranks display-name matches above content-only hits")
    func spotlightRelevanceRanking() throws {
        let syntheticHome = "/Users/test"
        let candidates = [
            SpotlightCandidate(
                path: "/Users/test/Library/Application Support/CrashReporter/Intervals_999.plist",
                displayName: "Intervals_999.plist",
                kind: .file,
                modifiedAt: 2_000_000_000,
                kindLabel: "Property List",
                contentRelevance: 1.0
            ),
            SpotlightCandidate(
                path: "/Users/test/Library/Application Support/BraveSoftware/Brave-Browser/list.txt",
                displayName: "list.txt",
                kind: .file,
                modifiedAt: 1_999_999_999,
                kindLabel: "Plain Text",
                contentRelevance: 1.0
            ),
            SpotlightCandidate(
                path: "/Users/test/Code/README.md",
                displayName: "README.md",
                kind: .file,
                modifiedAt: 1_900_000_000,
                kindLabel: "Markdown",
                contentRelevance: 0.9
            ),
            SpotlightCandidate(
                path: "/Users/test/Code/SpotlightHotkeyHelper.swift",
                displayName: "SpotlightHotkeyHelper.swift",
                kind: .file,
                modifiedAt: 1_890_000_000,
                kindLabel: "Swift Source",
                contentRelevance: 0.85
            ),
            SpotlightCandidate(
                path: "/Users/test/Code/privacy-and-operational-controls.md",
                displayName: "privacy-and-operational-controls.md",
                kind: .file,
                modifiedAt: 1_500_000_000,
                kindLabel: "Markdown",
                contentRelevance: 0.4
            ),
            SpotlightCandidate(
                path: "/Users/test/Code/privacy-and-operational-controls",
                displayName: "privacy-and-operational-controls",
                kind: .folder,
                modifiedAt: 1_400_000_000,
                kindLabel: "Folder",
                contentRelevance: 0.35
            ),
        ]

        let results = NSMetadataSpotlightBackend.rankSpotlightCandidates(
            candidates,
            query: ParsedQuery("privacy"),
            limit: 10,
            homeDirectory: syntheticHome
        )

        let paths = results.map(\.item.path)
        #expect(!paths.contains { $0.contains("CrashReporter") })
        #expect(!paths.contains { $0.contains("BraveSoftware") })
        #expect(results.count == 4)
        #expect(results[0].item.name == "privacy-and-operational-controls.md")
        #expect(results[1].item.name == "privacy-and-operational-controls")
        #expect(results[0].matchSource == .filename)
        #expect(results[1].matchSource == .filename)
        #expect(results[2].matchSource == .fileContent)
        #expect(results[3].matchSource == .fileContent)
        #expect(results[0].score > results[2].score)
        #expect(results[1].score > results[2].score)
    }

    @Test("rankSpotlightCandidates applies deterministic multiword recency and coverage fallback when relevance is zero")
    func spotlightMultiwordFallbackWhenRelevanceAbsent() {
        let syntheticHome = "/Users/test"
        let now: TimeInterval = 1_760_000_000
        let sameModified: TimeInterval = now - 200 * 86_400

        let candidates = [
            SpotlightCandidate(
                path: "/Users/test/Documents/operating_budget_a.pdf",
                displayName: "operating_budget_a.pdf",
                kind: .file,
                modifiedAt: sameModified,
                lastUsedAt: now - 180 * 86_400,
                kindLabel: "PDF Document",
                contentRelevance: 0
            ),
            SpotlightCandidate(
                path: "/Users/test/Documents/operating_budget_b.pdf",
                displayName: "operating_budget_b.pdf",
                kind: .file,
                modifiedAt: sameModified,
                lastUsedAt: now - 1 * 86_400,
                kindLabel: "PDF Document",
                contentRelevance: 0
            ),
        ]

        let results = NSMetadataSpotlightBackend.rankSpotlightCandidates(
            candidates,
            query: ParsedQuery("operating budget"),
            limit: 10,
            homeDirectory: syntheticHome,
            now: now
        )

        // Alphabetical order would put operating_budget_a.pdf first; recency decay promotes _b.
        #expect(results.map(\.item.name) == ["operating_budget_b.pdf", "operating_budget_a.pdf"])
        #expect(results[0].score > results[1].score)
    }

    @Test("mapMetadataItems scans past 550 excluded Library entries and retrieves query-level relevance")
    func spotlightMapMetadataItemsScansPastNoiseAndReadsQueryRelevance() {
        let syntheticHome = "/Users/test"
        let pathKey = kMDItemPath as String
        let nameKey = kMDItemDisplayName as String
        let typeKey = kMDItemContentTypeTree as String
        let modifiedKey = kMDItemFSContentChangeDate as String

        var items: [StubMetadataItem] = []
        items.reserveCapacity(552)
        for index in 0..<550 {
            items.append(
                StubMetadataItem(
                    attributes: [
                        pathKey: "\(syntheticHome)/Library/Application Support/Noise/item_\(index).plist",
                        nameKey: "item_\(index).plist",
                        typeKey: ["com.apple.property-list"],
                        modifiedKey: Date(timeIntervalSince1970: 1_750_000_000),
                    ]
                )
            )
        }

        let targetPath = "\(syntheticHome)/Code/privacy-and-operational-controls"
        items.append(
            StubMetadataItem(
                attributes: [
                    pathKey: targetPath,
                    nameKey: "privacy-and-operational-controls",
                    typeKey: ["public.folder"],
                    modifiedKey: Date(timeIntervalSince1970: 1_750_000_000),
                ]
            )
        )
        items.append(
            StubMetadataItem(
                attributes: [
                    pathKey: "\(syntheticHome)/Code/privacy-and-operational-controlz",
                    nameKey: "privacy-and-operational-controlz",
                    typeKey: ["public.folder"],
                    modifiedKey: Date(timeIntervalSince1970: 1_750_000_000),
                ]
            )
        )

        // Query-level relevance is supplied only via NSMetadataQuery.value(ofAttribute:forResultAt:),
        // not via NSMetadataItem.value(forAttribute:).
        let stubQuery = StubMetadataQuery(
            items: items,
            relevanceByIndex: [550: 0.05, 551: 0.95]
        )

        let results = NSMetadataSpotlightBackend.mapMetadataItems(
            from: stubQuery,
            query: ParsedQuery("privacy"),
            limit: 25,
            homeDirectory: syntheticHome,
            now: 1_750_003_600
        )

        #expect(results.count == 2)
        #expect(results.contains { $0.item.path == targetPath })
        // Item 551 (privacy-and-operational-controlz) gets relevance 0.95 from value(ofAttribute:forResultAt:)
        // while item 550 (privacy-and-operational-controls) gets 0.05 and sorts first alphabetically.
        #expect(results[0].lexicalScore == results[1].lexicalScore)
        #expect(results[0].item.name == "privacy-and-operational-controlz")
        #expect(results[1].item.name == "privacy-and-operational-controls")
        #expect(results[0].score > results[1].score)
    }

    @Test("QuerySession resumes continuation cleanly on pre-attach cancellation, gathering cancellation, start failure, and double completion")
    @MainActor
    func spotlightQuerySessionLifecycle() async throws {
        let predicate = try #require(NSMetadataSpotlightBackend.buildFilenamePredicate(for: ParsedQuery("privacy")))

        // 1. Pre-attach cancellation must not leak the continuation and must return .cancelled.
        let preCancelSession = NSMetadataSpotlightBackend.QuerySession(
            query: ParsedQuery("privacy"),
            predicate: predicate,
            limit: 25,
            timeoutSeconds: 1.0,
            homeDirectory: "/Users/test"
        )
        preCancelSession.cancel()
        var attachedBeforeCancel = true
        let preCancelResponse = await withCheckedContinuation { continuation in
            attachedBeforeCancel = preCancelSession.attach(continuation: continuation)
        }
        #expect(!attachedBeforeCancel)
        #expect(preCancelResponse.status == .cancelled)
        #expect(preCancelResponse.matches.isEmpty)

        // 2. Gathering cancellation resumes once with .cancelled and tears down query.
        let gatheringStub = StubMetadataQuery(items: [], startResult: true)
        let gatheringSession = NSMetadataSpotlightBackend.QuerySession(
            query: ParsedQuery("privacy"),
            predicate: predicate,
            limit: 25,
            timeoutSeconds: 5.0,
            homeDirectory: "/Users/test",
            queryFactory: { gatheringStub }
        )
        let gatheringResponse = await withCheckedContinuation { continuation in
            let attached = gatheringSession.attach(continuation: continuation)
            #expect(attached)
            gatheringSession.startOnMainActor()
            gatheringSession.cancel()
            // Second completion call after cancellation must be a no-op.
            gatheringSession.completeOnMainActor(status: .complete, collectResults: false)
        }
        #expect(gatheringResponse.status == .cancelled)
        #expect(gatheringResponse.matches.isEmpty)
        #expect(gatheringStub.startCalled)

        // 3. Double completeOnMainActor resumes exactly once with the first status.
        let doubleCompleteStub = StubMetadataQuery(items: [], startResult: true)
        let doubleCompleteSession = NSMetadataSpotlightBackend.QuerySession(
            query: ParsedQuery("privacy"),
            predicate: predicate,
            limit: 25,
            timeoutSeconds: 5.0,
            homeDirectory: "/Users/test",
            queryFactory: { doubleCompleteStub }
        )
        let doubleCompleteResponse = await withCheckedContinuation { continuation in
            let attached = doubleCompleteSession.attach(continuation: continuation)
            #expect(attached)
            doubleCompleteSession.startOnMainActor()
            doubleCompleteSession.completeOnMainActor(status: .complete, collectResults: false)
            doubleCompleteSession.completeOnMainActor(status: .timedOut, collectResults: false)
        }
        #expect(doubleCompleteResponse.status == .complete)
        #expect(doubleCompleteStub.stopCalled)

        // 4. mdQuery.start() returning false reports .unavailable instead of empty .complete.
        let failingStub = StubMetadataQuery(items: [], startResult: false)
        let failingSession = NSMetadataSpotlightBackend.QuerySession(
            query: ParsedQuery("privacy"),
            predicate: predicate,
            limit: 25,
            timeoutSeconds: 5.0,
            homeDirectory: "/Users/test",
            queryFactory: { failingStub }
        )
        let failingResponse = await withCheckedContinuation { continuation in
            let attached = failingSession.attach(continuation: continuation)
            #expect(attached)
            failingSession.startOnMainActor()
        }
        #expect(failingResponse.status == .unavailable)
        #expect(failingResponse.matches.isEmpty)
    }

    @Test("QuerySession gathering progress ignores excluded noise items when checking early completion")
    @MainActor
    func spotlightProgressIgnoresNoiseCount() async throws {
        let syntheticHome = "/Users/test"
        let pathKey = kMDItemPath as String
        let nameKey = kMDItemDisplayName as String
        let predicate = try #require(NSMetadataSpotlightBackend.buildFilenamePredicate(for: ParsedQuery("privacy")))

        let noiseItems = (0..<400).map { index in
            StubMetadataItem(
                attributes: [
                    pathKey: "\(syntheticHome)/Library/Application Support/Noise/file_\(index).plist",
                    nameKey: "file_\(index).plist",
                ]
            )
        }
        let stubQuery = StubMetadataQuery(items: noiseItems, startResult: true)
        let session = NSMetadataSpotlightBackend.QuerySession(
            query: ParsedQuery("privacy"),
            predicate: predicate,
            limit: 25,
            timeoutSeconds: 5.0,
            homeDirectory: syntheticHome,
            queryFactory: { stubQuery }
        )

        let response = await withCheckedContinuation { continuation in
            let attached = session.attach(continuation: continuation)
            #expect(attached)
            session.startOnMainActor()
            // Even past the 0.25s elapsed threshold, 400 excluded noise items must NOT complete early.
            session.handleGatheringProgressOnMainActor(
                earlyAcceptedThreshold: 100,
                now: CFAbsoluteTimeGetCurrent() + 1.0
            )
            #expect(!stubQuery.stopCalled)
            session.completeOnMainActor(status: .timedOut, collectResults: false)
        }
        #expect(response.status == .timedOut)
    }

    @Test("QuerySession gathering progress completes early once accepted non-noise threshold and elapsed floor are met")
    @MainActor
    func spotlightProgressCompletesEarlyWithAcceptedResults() async throws {
        let syntheticHome = "/Users/test"
        let pathKey = kMDItemPath as String
        let nameKey = kMDItemDisplayName as String
        let predicate = try #require(NSMetadataSpotlightBackend.buildFilenamePredicate(for: ParsedQuery("privacy")))
        #expect(!predicate.predicateFormat.contains(kMDItemTextContent as String))
        #expect(predicate.predicateFormat.contains(kMDItemDisplayName as String))

        let validItems = (0..<100).map { index in
            StubMetadataItem(
                attributes: [
                    pathKey: "\(syntheticHome)/Code/privacy_\(index).md",
                    nameKey: "privacy_\(index).md",
                ]
            )
        }
        let stubQuery = StubMetadataQuery(items: validItems, startResult: true)
        let session = NSMetadataSpotlightBackend.QuerySession(
            query: ParsedQuery("privacy"),
            predicate: predicate,
            limit: 25,
            timeoutSeconds: 5.0,
            homeDirectory: syntheticHome,
            queryFactory: { stubQuery }
        )

        let response = await withCheckedContinuation { continuation in
            let attached = session.attach(continuation: continuation)
            #expect(attached)
            session.startOnMainActor()
            // Before elapsed floor (0.25s), must keep gathering.
            session.handleGatheringProgressOnMainActor(
                earlyAcceptedThreshold: 100,
                now: CFAbsoluteTimeGetCurrent() + 0.05
            )
            #expect(!stubQuery.stopCalled)
            // After elapsed floor with 100 accepted non-noise items, completes early.
            session.handleGatheringProgressOnMainActor(
                earlyAcceptedThreshold: 100,
                now: CFAbsoluteTimeGetCurrent() + 0.35
            )
            #expect(stubQuery.stopCalled)
        }
        #expect(response.status == .complete)
        #expect(response.matches.count == 25)
    }

    @Test("SpotlightSearchSource.searchWithStatus propagates unavailable and timedOut statuses")
    func spotlightSourcePropagatesStatus() async {
        let unavailableSource = SpotlightSearchSource(
            backend: StubStatusSpotlightBackend(
                response: SpotlightSearchResponse(matches: [], status: .unavailable)
            )
        )
        let unavailableResponse = await unavailableSource.searchWithStatus(
            query: ParsedQuery("privacy"),
            limit: 25
        )
        #expect(unavailableResponse.status == .unavailable)
        #expect(unavailableResponse.matches.isEmpty)

        let timedOutSource = SpotlightSearchSource(
            backend: StubStatusSpotlightBackend(
                response: SpotlightSearchResponse(matches: [], status: .timedOut)
            )
        )
        let timedOutResponse = await timedOutSource.searchWithStatus(
            query: ParsedQuery("privacy"),
            limit: 25
        )
        #expect(timedOutResponse.status == .timedOut)
        #expect(timedOutResponse.matches.isEmpty)
    }

    @Test("NSMetadataSpotlightBackend.mergeMatches prefers filename hits over content hits and deduplicates")
    func spotlightMergePrefersFilenameHits() {
        let path = "/Users/test/Code/privacy-and-operational-controls.md"
        let item = IndexedItem(id: -1, path: path, name: "privacy-and-operational-controls.md", kind: .file)
        let filenameMatch = SearchMatch(
            id: "spotlight:\(path)",
            item: item,
            score: 200,
            lexicalScore: 160,
            matchSource: .filename
        )
        let contentMatch = SearchMatch(
            id: "spotlight:\(path)",
            item: item,
            score: 250,
            lexicalScore: 0,
            snippet: "Matched in file content",
            matchSource: .fileContent
        )

        let merged = NSMetadataSpotlightBackend.mergeMatches(
            primary: [contentMatch],
            secondary: [filenameMatch],
            limit: 10
        )
        #expect(merged.count == 1)
        #expect(merged[0].matchSource == .filename)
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
