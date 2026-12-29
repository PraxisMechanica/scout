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
    private var items: [StubMetadataItem]
    private var relevanceByIndex: [Int: Double]
    private let startResult: Bool
    private let itemsRevealedOnStop: [StubMetadataItem]?
    private let onResultRead: ((Int) -> Void)?
    private(set) var startCalled = false
    private(set) var stopCallCount = 0
    private(set) var resultReadCount = 0
    var stopCalled: Bool { stopCallCount > 0 }

    init(
        items: [StubMetadataItem],
        relevanceByIndex: [Int: Double] = [:],
        startResult: Bool = false,
        itemsRevealedOnStop: [StubMetadataItem]? = nil,
        onResultRead: ((Int) -> Void)? = nil
    ) {
        self.items = items
        self.relevanceByIndex = relevanceByIndex
        self.startResult = startResult
        self.itemsRevealedOnStop = itemsRevealedOnStop
        self.onResultRead = onResultRead
        super.init()
    }

    func replaceItems(_ newItems: [StubMetadataItem], relevanceByIndex: [Int: Double] = [:]) {
        self.items = newItems
        self.relevanceByIndex = relevanceByIndex
    }

    func resetResultReadCount() {
        resultReadCount = 0
    }

    override var resultCount: Int {
        items.count
    }

    override func result(at idx: Int) -> Any {
        resultReadCount += 1
        onResultRead?(idx)
        return items[idx]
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
        stopCallCount += 1
        if let revealed = itemsRevealedOnStop {
            items = revealed
        }
    }
}

private final class AtomicFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool

    init(_ initialValue: Bool = false) {
        self.value = initialValue
    }

    func set(_ newValue: Bool) {
        lock.lock()
        value = newValue
        lock.unlock()
    }

    func get() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

private final class AtomicInt: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int

    init(_ initialValue: Int = 0) {
        self.value = initialValue
    }

    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }

    func get() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return value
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

    @Test("rankSpotlightCandidates strictly orders content-only equal-lexical candidates by content relevance")
    func spotlightContentOnlyEqualLexicalRelevanceOrdering() {
        let syntheticHome = "/Users/test"
        let sharedTimestamp: TimeInterval = 1_750_000_000
        let candidates = [
            SpotlightCandidate(
                path: "/Users/test/Code/notes_a.md",
                displayName: "notes_a.md",
                kind: .file,
                modifiedAt: sharedTimestamp,
                kindLabel: "Markdown",
                contentRelevance: 0.10,
                isFromFilenameQuery: false
            ),
            SpotlightCandidate(
                path: "/Users/test/Code/notes_b.md",
                displayName: "notes_b.md",
                kind: .file,
                modifiedAt: sharedTimestamp,
                kindLabel: "Markdown",
                contentRelevance: 0.95,
                isFromFilenameQuery: false
            ),
        ]

        let results = NSMetadataSpotlightBackend.rankSpotlightCandidates(
            candidates,
            query: ParsedQuery("budget"),
            limit: 10,
            homeDirectory: syntheticHome,
            now: sharedTimestamp + 3_600
        )

        #expect(results.count == 2)
        #expect(results[0].matchSource == .fileContent)
        #expect(results[1].matchSource == .fileContent)
        // Zeroing content-only relevance falls back to alphabetical tie-breaking (notes_a.md first).
        #expect(results.map(\.item.name) == ["notes_b.md", "notes_a.md"])
        #expect(results[0].lexicalScore == results[1].lexicalScore)
        #expect(results[0].score > results[1].score)
    }

    @Test("rankSpotlightCandidates applies multiword independent term coverage boost to content-only hits")
    func spotlightContentOnlyMultiwordCoverageFallback() {
        let syntheticHome = "/Users/test"
        let sharedTimestamp: TimeInterval = 1_760_000_000

        let candidates = [
            SpotlightCandidate(
                path: "/Users/test/Documents/misc/notes_a.pdf",
                displayName: "notes_a.pdf",
                kind: .file,
                modifiedAt: sharedTimestamp,
                lastUsedAt: sharedTimestamp,
                kindLabel: "PDF Document",
                contentRelevance: 0,
                isFromFilenameQuery: false
            ),
            SpotlightCandidate(
                path: "/Users/test/Documents/alpha/notes_b.pdf",
                displayName: "notes_b.pdf",
                kind: .file,
                modifiedAt: sharedTimestamp,
                lastUsedAt: sharedTimestamp,
                kindLabel: "PDF Document",
                contentRelevance: 0,
                isFromFilenameQuery: false
            ),
        ]

        let results = NSMetadataSpotlightBackend.rankSpotlightCandidates(
            candidates,
            query: ParsedQuery("alpha beta"),
            limit: 10,
            homeDirectory: syntheticHome,
            now: sharedTimestamp + 3_600
        )

        #expect(results.count == 2)
        #expect(results[0].matchSource == .fileContent)
        #expect(results[1].matchSource == .fileContent)
        // Removing path coverage boost falls back to alphabetical tie-breaking (notes_a.pdf first).
        #expect(results.map(\.item.name) == ["notes_b.pdf", "notes_a.pdf"])
        #expect(results[0].score > results[1].score)
    }

    @Test("mapMetadataItems maps kMDItemLastUsedDate for content-only multiword recency fallback")
    func spotlightMetadataMappedLastUsedDateRecencyFallback() {
        let syntheticHome = "/Users/test"
        let now: TimeInterval = 1_760_000_000
        let sameModified = Date(timeIntervalSince1970: now - 200 * 86_400)
        let pathKey = kMDItemPath as String
        let nameKey = kMDItemDisplayName as String
        let typeKey = kMDItemContentTypeTree as String
        let modifiedKey = kMDItemFSContentChangeDate as String
        let lastUsedKey = kMDItemLastUsedDate as String

        let stubQuery = StubMetadataQuery(
            items: [
                StubMetadataItem(
                    attributes: [
                        pathKey: "\(syntheticHome)/Documents/doc_a.pdf",
                        nameKey: "doc_a.pdf",
                        typeKey: ["com.adobe.pdf"],
                        modifiedKey: sameModified,
                        lastUsedKey: Date(timeIntervalSince1970: now - 180 * 86_400),
                    ]
                ),
                StubMetadataItem(
                    attributes: [
                        pathKey: "\(syntheticHome)/Documents/doc_b.pdf",
                        nameKey: "doc_b.pdf",
                        typeKey: ["com.adobe.pdf"],
                        modifiedKey: sameModified,
                        lastUsedKey: Date(timeIntervalSince1970: now - 1 * 86_400),
                    ]
                ),
            ]
        )

        let results = NSMetadataSpotlightBackend.mapMetadataItems(
            from: stubQuery,
            query: ParsedQuery("alpha beta"),
            limit: 10,
            isFromFilenameQuery: false,
            homeDirectory: syntheticHome,
            now: now
        )

        #expect(results.count == 2)
        #expect(results[0].matchSource == .fileContent)
        #expect(results[1].matchSource == .fileContent)
        // Removing kMDItemLastUsedDate mapping or recency fallback puts doc_a.pdf first.
        #expect(results.map(\.item.name) == ["doc_b.pdf", "doc_a.pdf"])
        #expect(results[0].score > results[1].score)
    }

    @Test("rankSpotlightCandidates preserves diacritic filename provenance and outranks 25 content hits at limit 25")
    func spotlightDiacriticFilenameProvenance() {
        let syntheticHome = "/Users/test"
        let now: TimeInterval = 1_760_000_000

        var candidates: [SpotlightCandidate] = (0..<25).map { index in
            SpotlightCandidate(
                path: "\(syntheticHome)/Documents/content_\(index).pdf",
                displayName: "content_\(index).pdf",
                kind: .file,
                modifiedAt: now,
                kindLabel: "PDF Document",
                contentRelevance: 0.95,
                isFromFilenameQuery: false
            )
        }
        candidates.append(
            SpotlightCandidate(
                path: "\(syntheticHome)/Documents/résumé.pdf",
                displayName: "résumé.pdf",
                kind: .file,
                modifiedAt: now - 86_400,
                kindLabel: "PDF Document",
                contentRelevance: 0.0,
                isFromFilenameQuery: true
            )
        )

        let results = NSMetadataSpotlightBackend.rankSpotlightCandidates(
            candidates,
            query: ParsedQuery("resume"),
            limit: 25,
            homeDirectory: syntheticHome,
            now: now
        )

        #expect(results.count == 25)
        #expect(results[0].item.name == "résumé.pdf")
        #expect(results[0].matchSource == .filename)
        #expect(results[0].snippet == nil)
        #expect(results[0].score > results[1].score)

        // Also ensure diacritic folding classifies résumé.pdf as .filename even without filename-query flag.
        let nonProvenanceResults = NSMetadataSpotlightBackend.rankSpotlightCandidates(
            [
                SpotlightCandidate(
                    path: "\(syntheticHome)/Documents/résumé.pdf",
                    displayName: "résumé.pdf",
                    kind: .file,
                    modifiedAt: now,
                    kindLabel: "PDF Document",
                    contentRelevance: 0.0,
                    isFromFilenameQuery: false
                ),
            ],
            query: ParsedQuery("resume"),
            limit: 5,
            homeDirectory: syntheticHome,
            now: now
        )
        #expect(nonProvenanceResults.first?.matchSource == .filename)
    }

    @Test("extractCandidates scans past 10,500 excluded rows and reports hitRawLimit when ceiling prevents complete scan")
    @MainActor
    func spotlightRawScanStarvationAndPartialLimit() async throws {
        let syntheticHome = "/Users/test"
        let pathKey = kMDItemPath as String
        let nameKey = kMDItemDisplayName as String
        let predicate = try #require(NSMetadataSpotlightBackend.buildFilenamePredicate(for: ParsedQuery("target")))

        // 1. 10,500 noise rows before 1 valid target must still return the target (no silent starvation).
        var itemsWithTarget = (0..<10_500).map { index in
            StubMetadataItem(
                attributes: [
                    pathKey: "\(syntheticHome)/Library/Caches/noise_\(index).plist",
                    nameKey: "noise_\(index).plist",
                ]
            )
        }
        let targetPath = "\(syntheticHome)/Code/target.md"
        itemsWithTarget.append(
            StubMetadataItem(
                attributes: [
                    pathKey: targetPath,
                    nameKey: "target.md",
                ]
            )
        )
        let targetQuery = StubMetadataQuery(items: itemsWithTarget)
        let extractedTarget = NSMetadataSpotlightBackend.extractCandidates(
            from: targetQuery,
            limit: 25,
            isFromFilenameQuery: true,
            homeDirectory: syntheticHome
        )
        #expect(extractedTarget.candidates.count == 1)
        #expect(extractedTarget.candidates[0].path == targetPath)
        #expect(!extractedTarget.hitRawLimit)

        // 2. Exceeding raw scan ceiling with 0 valid rows must return .partialLimit instead of .complete.
        let noiseCount = NSMetadataSpotlightBackend.maxRawScanLimit + 100
        let allNoise = (0..<noiseCount).map { index in
            StubMetadataItem(
                attributes: [
                    pathKey: "\(syntheticHome)/Library/Caches/noise_\(index).plist",
                    nameKey: "noise_\(index).plist",
                ]
            )
        }
        let noiseQuery = StubMetadataQuery(items: allNoise, startResult: true)
        let session = NSMetadataSpotlightBackend.QuerySession(
            query: ParsedQuery("target"),
            predicate: predicate,
            limit: 25,
            isFromFilenameQuery: true,
            timeoutSeconds: 5.0,
            homeDirectory: syntheticHome,
            queryFactory: { noiseQuery }
        )
        let response = await withCheckedContinuation { continuation in
            let attached = session.attach(continuation: continuation)
            #expect(attached)
            session.startOnMainActor()
            session.completeOnMainActor(status: .complete, collectResults: true)
        }
        #expect(response.status == .partialLimit)
        #expect(response.matches.isEmpty)
        #expect(noiseQuery.stopCallCount == 1)
    }

    @Test("QuerySession timeout stops query before reading results so pending rows flushed by stop() are returned")
    @MainActor
    func spotlightTimeoutStopsBeforeMapping() async throws {
        let syntheticHome = "/Users/test"
        let pathKey = kMDItemPath as String
        let nameKey = kMDItemDisplayName as String
        let predicate = try #require(NSMetadataSpotlightBackend.buildFilenamePredicate(for: ParsedQuery("flushed")))

        let flushedItem = StubMetadataItem(
            attributes: [
                pathKey: "\(syntheticHome)/Code/flushed.md",
                nameKey: "flushed.md",
            ]
        )
        let stubQuery = StubMetadataQuery(
            items: [],
            startResult: true,
            itemsRevealedOnStop: [flushedItem]
        )
        let session = NSMetadataSpotlightBackend.QuerySession(
            query: ParsedQuery("flushed"),
            predicate: predicate,
            limit: 25,
            isFromFilenameQuery: true,
            timeoutSeconds: 5.0,
            homeDirectory: syntheticHome,
            queryFactory: { stubQuery }
        )

        let response = await withCheckedContinuation { continuation in
            let attached = session.attach(continuation: continuation)
            #expect(attached)
            session.startOnMainActor()
            session.completeOnMainActor(status: .timedOut, collectResults: true)
        }
        #expect(response.status == .timedOut)
        #expect(response.matches.count == 1)
        #expect(response.matches[0].item.name == "flushed.md")
        #expect(stubQuery.stopCallCount == 1)
    }

    @Test("QuerySession gathering progress re-evaluates fresh snapshot after removals and front insertions")
    @MainActor
    func spotlightProgressNonAppendOnlySnapshot() async throws {
        let syntheticHome = "/Users/test"
        let pathKey = kMDItemPath as String
        let nameKey = kMDItemDisplayName as String
        let predicate = try #require(NSMetadataSpotlightBackend.buildFilenamePredicate(for: ParsedQuery("privacy")))

        let acceptedItems = (0..<100).map { index in
            StubMetadataItem(
                attributes: [
                    pathKey: "\(syntheticHome)/Code/privacy_\(index).md",
                    nameKey: "privacy_\(index).md",
                ]
            )
        }
        let noiseItems = (0..<100).map { index in
            StubMetadataItem(
                attributes: [
                    pathKey: "\(syntheticHome)/Library/Application Support/Noise/noise_\(index).plist",
                    nameKey: "noise_\(index).plist",
                ]
            )
        }

        // (a) Replacing 100 accepted rows with 100 noise rows before the check must NOT complete early.
        let replaceStub = StubMetadataQuery(items: acceptedItems, startResult: true)
        let replaceSession = NSMetadataSpotlightBackend.QuerySession(
            query: ParsedQuery("privacy"),
            predicate: predicate,
            limit: 25,
            isFromFilenameQuery: true,
            timeoutSeconds: 5.0,
            homeDirectory: syntheticHome,
            queryFactory: { replaceStub }
        )
        let replaceResponse = await withCheckedContinuation { continuation in
            let attached = replaceSession.attach(continuation: continuation)
            #expect(attached)
            replaceSession.startOnMainActor()
            // Before elapsed floor, check returns early.
            replaceSession.handleGatheringProgressOnMainActor(
                earlyAcceptedThreshold: 100,
                now: CFAbsoluteTimeGetCurrent() + 0.05
            )
            // Replace accepted rows with noise rows.
            replaceStub.replaceItems(noiseItems)
            replaceSession.handleGatheringProgressOnMainActor(
                earlyAcceptedThreshold: 100,
                now: CFAbsoluteTimeGetCurrent() + 0.35
            )
            #expect(replaceStub.stopCallCount == 0)
            replaceSession.completeOnMainActor(status: .timedOut, collectResults: true)
        }
        #expect(replaceResponse.status == .timedOut)
        #expect(replaceResponse.matches.isEmpty)

        // (b) Inserting 100 accepted rows ahead of 400 noise rows must complete early.
        let initialNoise = (0..<400).map { index in
            StubMetadataItem(
                attributes: [
                    pathKey: "\(syntheticHome)/Library/Application Support/Noise/file_\(index).plist",
                    nameKey: "file_\(index).plist",
                ]
            )
        }
        let prependStub = StubMetadataQuery(items: initialNoise, startResult: true)
        let prependSession = NSMetadataSpotlightBackend.QuerySession(
            query: ParsedQuery("privacy"),
            predicate: predicate,
            limit: 25,
            isFromFilenameQuery: true,
            timeoutSeconds: 5.0,
            homeDirectory: syntheticHome,
            queryFactory: { prependStub }
        )
        let prependResponse = await withCheckedContinuation { continuation in
            let attached = prependSession.attach(continuation: continuation)
            #expect(attached)
            prependSession.startOnMainActor()
            let t0 = CFAbsoluteTimeGetCurrent()
            prependSession.handleGatheringProgressOnMainActor(
                earlyAcceptedThreshold: 100,
                now: t0 + 0.35
            )
            #expect(prependStub.stopCallCount == 0)
            prependStub.replaceItems(acceptedItems + initialNoise)
            prependStub.resetResultReadCount()
            prependSession.handleGatheringProgressOnMainActor(
                earlyAcceptedThreshold: 100,
                now: t0 + 0.50
            )
            #expect(prependStub.stopCallCount == 1)
        }
        #expect(prependResponse.status == .complete)
        #expect(prependResponse.matches.count == 25)
    }

    @Test("QuerySession gathering progress stops scanning on threshold and immediately on cancellation")
    @MainActor
    func spotlightProgressStopsOnThresholdAndCancellation() async throws {
        let syntheticHome = "/Users/test"
        let pathKey = kMDItemPath as String
        let nameKey = kMDItemDisplayName as String
        let predicate = try #require(NSMetadataSpotlightBackend.buildFilenamePredicate(for: ParsedQuery("item")))

        let validBatch = (0..<10_000).map { index in
            StubMetadataItem(
                attributes: [
                    pathKey: "\(syntheticHome)/Code/item_\(index).md",
                    nameKey: "item_\(index).md",
                ]
            )
        }

        // 1. Threshold hit on 10,000-row batch must stop scanning right at 100 (NOT 10,000).
        let thresholdStub = StubMetadataQuery(items: validBatch, startResult: true)
        let thresholdSession = NSMetadataSpotlightBackend.QuerySession(
            query: ParsedQuery("item"),
            predicate: predicate,
            limit: 25,
            isFromFilenameQuery: true,
            timeoutSeconds: 5.0,
            homeDirectory: syntheticHome,
            queryFactory: { thresholdStub }
        )
        let thresholdResponse = await withCheckedContinuation { continuation in
            let attached = thresholdSession.attach(continuation: continuation)
            #expect(attached)
            thresholdSession.startOnMainActor()
            thresholdSession.handleGatheringProgressOnMainActor(
                earlyAcceptedThreshold: 100,
                now: CFAbsoluteTimeGetCurrent() + 0.35
            )
            // Progress check stopped at 100 rows; collection reads at most maxAccepted (300) rows.
            #expect(thresholdStub.stopCallCount == 1)
            #expect(thresholdStub.resultReadCount <= 400)
        }
        #expect(thresholdResponse.status == .complete)
        #expect(thresholdResponse.matches.count == 25)

        // 2. Cancellation during read #0 must stop before read #1 (1 read, not 10,000).
        var cancelSessionRef: NSMetadataSpotlightBackend.QuerySession?
        let cancelOnFirstReadStub = StubMetadataQuery(
            items: validBatch,
            startResult: true,
            onResultRead: { idx in
                if idx == 0 {
                    cancelSessionRef?.cancel()
                }
            }
        )
        let cancelSession = NSMetadataSpotlightBackend.QuerySession(
            query: ParsedQuery("item"),
            predicate: predicate,
            limit: 25,
            isFromFilenameQuery: true,
            timeoutSeconds: 5.0,
            homeDirectory: syntheticHome,
            queryFactory: { cancelOnFirstReadStub }
        )
        cancelSessionRef = cancelSession
        let cancelResponse = await withCheckedContinuation { continuation in
            let attached = cancelSession.attach(continuation: continuation)
            #expect(attached)
            cancelSession.startOnMainActor()
            cancelSession.handleGatheringProgressOnMainActor(
                earlyAcceptedThreshold: 100,
                now: CFAbsoluteTimeGetCurrent() + 0.35
            )
        }
        #expect(cancelResponse.status == .cancelled)
        #expect(cancelOnFirstReadStub.resultReadCount == 1)
    }

    @Test("Split-query cancellation discards stale matches and returns empty .cancelled response")
    func spotlightSplitQueryCancellationDiscardsStaleMatches() async {
        let sampleMatch = SearchMatch(
            id: "spotlight:/Users/test/Code/report.md",
            item: IndexedItem(id: -1, path: "/Users/test/Code/report.md", name: "report.md", kind: .file),
            score: 400,
            lexicalScore: 360,
            matchSource: .filename
        )
        let filenameDone = AtomicFlag(false)

        let backend = NSMetadataSpotlightBackend(timeoutSeconds: 5.0) { _, _, _, isFromFilenameQuery in
            if isFromFilenameQuery {
                filenameDone.set(true)
                return SpotlightSearchResponse(matches: [sampleMatch], status: .complete)
            }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
            return SpotlightSearchResponse(matches: [], status: .cancelled)
        }

        let task = Task {
            await backend.searchWithStatus(query: ParsedQuery("report"), limit: 25)
        }

        for _ in 0..<100 where !filenameDone.get() {
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        #expect(filenameDone.get())
        task.cancel()

        let response = await task.value
        #expect(response.status == .cancelled)
        #expect(response.matches.isEmpty)
    }

    @Test("searchStreaming delivers filename matches incrementally before content query completes")
    func spotlightStreamingDeliversFilenameFirst() async {
        let fnMatch = SearchMatch(
            id: "spotlight:/Users/test/Code/report.md",
            item: IndexedItem(id: -1, path: "/Users/test/Code/report.md", name: "report.md", kind: .file),
            score: 400,
            lexicalScore: 360,
            matchSource: .filename
        )
        let contentMatch = SearchMatch(
            id: "spotlight:/Users/test/Code/notes.md",
            item: IndexedItem(id: -2, path: "/Users/test/Code/notes.md", name: "notes.md", kind: .file),
            score: 200,
            lexicalScore: 0,
            snippet: "Matched in file content",
            matchSource: .fileContent
        )
        let contentFinished = AtomicFlag(false)
        let partialDeliveredBeforeContent = AtomicFlag(false)

        let backend = NSMetadataSpotlightBackend(timeoutSeconds: 5.0) { _, _, _, isFromFilenameQuery in
            if isFromFilenameQuery {
                return SpotlightSearchResponse(matches: [fnMatch], status: .complete)
            }
            try? await Task.sleep(nanoseconds: 80_000_000)
            contentFinished.set(true)
            return SpotlightSearchResponse(matches: [contentMatch], status: .complete)
        }

        let finalResponse = await backend.searchStreaming(
            query: ParsedQuery("report"),
            limit: 25
        ) { partial in
            if !contentFinished.get() && partial.matches.map(\.id) == [fnMatch.id] {
                partialDeliveredBeforeContent.set(true)
            }
        }

        #expect(partialDeliveredBeforeContent.get())
        #expect(finalResponse.status == .complete)
        #expect(finalResponse.matches.count == 2)
    }

    @Test("combineStatuses, systemSetting skipping, and SpotlightFooterFormatter never disguise partial failures as plain mds")
    func spotlightPartialStatusesAndFooterAttribution() async {
        let settingsMatches = (0..<5).map { idx in
            SearchMatch(
                id: "settings:\(idx)",
                item: IndexedItem(id: Int64(-100 - idx), path: "x-apple.systempreferences:\(idx)", name: "Setting \(idx)", kind: .systemSetting),
                score: 500,
                matchSource: .systemSetting
            )
        }
        let metadataHit = SearchMatch(
            id: "spotlight:/Users/test/Code/doc.md",
            item: IndexedItem(id: -1, path: "/Users/test/Code/doc.md", name: "doc.md", kind: .file),
            score: 400,
            matchSource: .filename
        )

        // 1. Complete empty + unavailable -> .partialUnavailable
        let partialUnavailableStatus = NSMetadataSpotlightBackend.combineStatuses(
            filename: .complete,
            content: .unavailable,
            taskCancelled: false
        )
        #expect(partialUnavailableStatus == .partialUnavailable)
        let partialUnavailableFooter = SpotlightFooterFormatter.rightText(
            matches: settingsMatches,
            elapsedMilliseconds: 1.2,
            status: partialUnavailableStatus,
            isSearching: false,
            hasQuery: true
        )
        #expect(partialUnavailableFooter.contains("settings"))
        #expect(partialUnavailableFooter.contains("partial"))
        #expect(partialUnavailableFooter.contains("unavailable"))
        #expect(!partialUnavailableFooter.contains("mds"))

        // 2. Complete (1 hit) + timedOut -> .partialTimeout
        let partialTimeoutStatus = NSMetadataSpotlightBackend.combineStatuses(
            filename: .complete,
            content: .timedOut,
            taskCancelled: false
        )
        #expect(partialTimeoutStatus == .partialTimeout)
        let partialTimeoutFooter = SpotlightFooterFormatter.rightText(
            matches: [metadataHit] + settingsMatches,
            elapsedMilliseconds: 650.0,
            status: partialTimeoutStatus,
            isSearching: false,
            hasQuery: true
        )
        #expect(partialTimeoutFooter.contains("6 hits"))
        #expect(partialTimeoutFooter.contains("mds"))
        #expect(partialTimeoutFooter.contains("settings"))
        #expect(partialTimeoutFooter.contains("timed out"))

        // 3. Timed out (1 hit) + timed out -> .timedOut
        let bothTimedOutStatus = NSMetadataSpotlightBackend.combineStatuses(
            filename: .timedOut,
            content: .timedOut,
            taskCancelled: false
        )
        #expect(bothTimedOutStatus == .timedOut)
        let bothTimedOutFooter = SpotlightFooterFormatter.rightText(
            matches: [metadataHit] + settingsMatches,
            elapsedMilliseconds: 650.0,
            status: bothTimedOutStatus,
            isSearching: false,
            hasQuery: true
        )
        #expect(bothTimedOutFooter.contains("6 hits"))
        #expect(bothTimedOutFooter.contains("timed out"))

        // 4. Both unavailable -> .unavailable
        #expect(
            NSMetadataSpotlightBackend.combineStatuses(
                filename: .unavailable,
                content: .unavailable,
                taskCancelled: false
            ) == .unavailable
        )

        // 5. settings:bluetooth skips metadata queries completely -> .skipped, never mds.
        let queryRunCount = AtomicInt(0)
        let skippingBackend = NSMetadataSpotlightBackend(timeoutSeconds: 5.0) { _, _, _, _ in
            _ = queryRunCount.increment()
            return SpotlightSearchResponse(matches: [], status: .complete)
        }
        let skippedResponse = await skippingBackend.searchWithStatus(
            query: ParsedQuery("settings:bluetooth"),
            limit: 25
        )
        #expect(skippedResponse.status == .skipped)
        #expect(skippedResponse.matches.isEmpty)
        #expect(queryRunCount.get() == 0)
        let skippedFooter = SpotlightFooterFormatter.rightText(
            matches: settingsMatches + [settingsMatches[0], settingsMatches[1]],
            elapsedMilliseconds: 1.0,
            status: .skipped,
            isSearching: false,
            hasQuery: true
        )
        #expect(skippedFooter.contains("7 hits"))
        #expect(skippedFooter.contains("settings"))
        #expect(!skippedFooter.contains("mds"))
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

        // 2. Gathering cancellation resumes once with .cancelled and tears down query (stop called exactly once
        // strictly from cancellation, BEFORE any separate late completion call).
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
        }
        for _ in 0..<50 where gatheringStub.stopCallCount == 0 {
            await Task.yield()
        }
        #expect(gatheringResponse.status == .cancelled)
        #expect(gatheringResponse.matches.isEmpty)
        #expect(gatheringStub.startCalled)
        #expect(gatheringStub.stopCallCount == 1)
        // Late completion after cancellation must be a no-op and must not call stop() a second time.
        gatheringSession.completeOnMainActor(status: .complete, collectResults: false)
        #expect(gatheringStub.stopCallCount == 1)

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
