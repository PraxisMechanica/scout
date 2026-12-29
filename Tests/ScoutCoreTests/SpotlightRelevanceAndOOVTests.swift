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
    private let counterLock = NSLock()
    private var _disableUpdatesCount = 0
    private var _enableUpdatesCount = 0
    private(set) var startCalled = false
    private(set) var stopCallCount = 0
    private(set) var resultReadCount = 0
    var stopCalled: Bool { stopCallCount > 0 }
    var disableUpdatesCount: Int {
        counterLock.lock()
        defer { counterLock.unlock() }
        return _disableUpdatesCount
    }
    var enableUpdatesCount: Int {
        counterLock.lock()
        defer { counterLock.unlock() }
        return _enableUpdatesCount
    }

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
        let item = items[idx]
        onResultRead?(idx)
        return item
    }

    override func value(ofAttribute attrName: String, forResultAt idx: Int) -> Any? {
        if attrName == NSMetadataQueryResultContentRelevanceAttribute {
            return relevanceByIndex[idx].map(NSNumber.init(value:))
        }
        return items[idx].value(forAttribute: attrName)
    }

    override func disableUpdates() {
        counterLock.lock()
        _disableUpdatesCount += 1
        counterLock.unlock()
    }
    override func enableUpdates() {
        counterLock.lock()
        _enableUpdatesCount += 1
        counterLock.unlock()
    }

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

private final class WeakBox<T: AnyObject>: @unchecked Sendable {
    weak var value: T?

    init(_ value: T? = nil) {
        self.value = value
    }
}

private final class AtomicArray<Element: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Element] = []

    func append(_ element: Element) {
        lock.lock()
        storage.append(element)
        lock.unlock()
    }

    func snapshot() -> [Element] {
        lock.lock()
        defer { lock.unlock() }
        return storage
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
        }
        #expect(prependStub.stopCallCount == 1)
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
        #expect(thresholdStub.disableUpdatesCount > 0)
        #expect(thresholdStub.disableUpdatesCount == thresholdStub.enableUpdatesCount)

        // 2. Cancellation during read #0 must stop before read #1 (1 read, not 10,000)
        // and must not retain the session, stub query, or fixture items.
        func runCancelOnFirstRead() async -> (
            response: SpotlightSearchResponse,
            readCount: Int,
            weakSession: WeakBox<NSMetadataSpotlightBackend.QuerySession>,
            weakQuery: WeakBox<StubMetadataQuery>,
            weakItem: WeakBox<StubMetadataItem>
        ) {
            let localBatch = (0..<10_000).map { index in
                StubMetadataItem(
                    attributes: [
                        pathKey: "\(syntheticHome)/Code/item_\(index).md",
                        nameKey: "item_\(index).md",
                    ]
                )
            }
            let weakItem = WeakBox(localBatch[0])
            let sessionBox = WeakBox<NSMetadataSpotlightBackend.QuerySession>()
            let stub = StubMetadataQuery(
                items: localBatch,
                startResult: true,
                onResultRead: { [weak sessionBox] idx in
                    if idx == 0 {
                        sessionBox?.value?.cancel()
                    }
                }
            )
            let weakQuery = WeakBox(stub)
            let session = NSMetadataSpotlightBackend.QuerySession(
                query: ParsedQuery("item"),
                predicate: predicate,
                limit: 25,
                isFromFilenameQuery: true,
                timeoutSeconds: 5.0,
                homeDirectory: syntheticHome,
                queryFactory: { [weak stub] in
                    stub ?? StubMetadataQuery(items: [], startResult: false)
                }
            )
            sessionBox.value = session
            let response = await withCheckedContinuation { continuation in
                let attached = session.attach(continuation: continuation)
                #expect(attached)
                session.startOnMainActor()
                session.handleGatheringProgressOnMainActor(
                    earlyAcceptedThreshold: 100,
                    now: CFAbsoluteTimeGetCurrent() + 0.35
                )
            }
            return (response, stub.resultReadCount, sessionBox, weakQuery, weakItem)
        }

        let cancelOutcome = await runCancelOnFirstRead()
        #expect(cancelOutcome.response.status == .cancelled)
        #expect(cancelOutcome.readCount == 1)
        // Drain any scheduled cleanup hop so weak references release cleanly.
        for _ in 0..<20 where cancelOutcome.weakSession.value != nil
            || cancelOutcome.weakQuery.value != nil
            || cancelOutcome.weakItem.value != nil
        {
            await Task.yield()
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        #expect(cancelOutcome.weakSession.value == nil)
        #expect(cancelOutcome.weakQuery.value == nil)
        #expect(cancelOutcome.weakItem.value == nil)
    }

    @Test("QuerySession exercises real progress notification, didFinishGathering notification, and timeout timer callbacks")
    @MainActor
    func spotlightRealCallbacksProgressFinishTimeout() async throws {
        let syntheticHome = "/Users/test"
        let pathKey = kMDItemPath as String
        let nameKey = kMDItemDisplayName as String
        let predicate = try #require(NSMetadataSpotlightBackend.buildFilenamePredicate(for: ParsedQuery("cb")))

        // 1. Real NSMetadataQueryGatheringProgress notification triggers early completion.
        let validItems = (0..<100).map { index in
            StubMetadataItem(
                attributes: [
                    pathKey: "\(syntheticHome)/Code/cb_\(index).md",
                    nameKey: "cb_\(index).md",
                ]
            )
        }
        let progressStub = StubMetadataQuery(items: validItems, startResult: true)
        let progressSession = NSMetadataSpotlightBackend.QuerySession(
            query: ParsedQuery("cb"),
            predicate: predicate,
            limit: 25,
            isFromFilenameQuery: true,
            timeoutSeconds: 2.0,
            homeDirectory: syntheticHome,
            queryFactory: { [weak progressStub] in
                progressStub ?? StubMetadataQuery(items: [], startResult: false)
            }
        )
        let progressWatchdog = DispatchWorkItem { [weak progressSession] in
            #expect(Bool(false), "Progress callback did not complete within 1.5s")
            progressSession?.cancel()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: progressWatchdog)
        let progressResponse = await withCheckedContinuation { continuation in
            let attached = progressSession.attach(continuation: continuation)
            #expect(attached)
            progressSession.startOnMainActor()
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 280_000_000)
                NotificationCenter.default.post(
                    name: .NSMetadataQueryGatheringProgress,
                    object: progressStub
                )
            }
        }
        progressWatchdog.cancel()
        #expect(progressResponse.status == .complete)
        #expect(progressResponse.matches.count == 25)
        #expect(progressStub.stopCallCount == 1)
        #expect(progressStub.disableUpdatesCount > 0)
        #expect(progressStub.disableUpdatesCount == progressStub.enableUpdatesCount)

        // 2. Real NSMetadataQueryDidFinishGathering notification completes with gathered match.
        let finishedItem = StubMetadataItem(
            attributes: [
                pathKey: "\(syntheticHome)/Code/finished_cb.md",
                nameKey: "finished_cb.md",
            ]
        )
        let finishStub = StubMetadataQuery(items: [finishedItem], startResult: true)
        let finishSession = NSMetadataSpotlightBackend.QuerySession(
            query: ParsedQuery("cb"),
            predicate: predicate,
            limit: 25,
            isFromFilenameQuery: true,
            timeoutSeconds: 2.0,
            homeDirectory: syntheticHome,
            queryFactory: { [weak finishStub] in
                finishStub ?? StubMetadataQuery(items: [], startResult: false)
            }
        )
        let finishWatchdog = DispatchWorkItem { [weak finishSession] in
            #expect(Bool(false), "DidFinishGathering callback did not complete within 1.5s")
            finishSession?.cancel()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: finishWatchdog)
        let finishResponse = await withCheckedContinuation { continuation in
            let attached = finishSession.attach(continuation: continuation)
            #expect(attached)
            finishSession.startOnMainActor()
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 20_000_000)
                NotificationCenter.default.post(
                    name: .NSMetadataQueryDidFinishGathering,
                    object: finishStub
                )
            }
        }
        finishWatchdog.cancel()
        #expect(finishResponse.status == .complete)
        #expect(finishResponse.matches.map(\.item.name) == ["finished_cb.md"])
        #expect(finishStub.stopCallCount == 1)
        #expect(finishStub.disableUpdatesCount > 0)
        #expect(finishStub.disableUpdatesCount == finishStub.enableUpdatesCount)

        // 3. Real scheduled timeout timer fires without manual completeOnMainActor call.
        let flushedItem = StubMetadataItem(
            attributes: [
                pathKey: "\(syntheticHome)/Code/timed_cb.md",
                nameKey: "timed_cb.md",
            ]
        )
        let timeoutStub = StubMetadataQuery(
            items: [],
            startResult: true,
            itemsRevealedOnStop: [flushedItem]
        )
        let timeoutSession = NSMetadataSpotlightBackend.QuerySession(
            query: ParsedQuery("cb"),
            predicate: predicate,
            limit: 25,
            isFromFilenameQuery: true,
            timeoutSeconds: 0.08,
            homeDirectory: syntheticHome,
            queryFactory: { [weak timeoutStub] in
                timeoutStub ?? StubMetadataQuery(items: [], startResult: false)
            }
        )
        let timeoutWatchdog = DispatchWorkItem { [weak timeoutSession] in
            #expect(Bool(false), "Timeout callback did not complete within 1.5s")
            timeoutSession?.cancel()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: timeoutWatchdog)
        let timeoutResponse = await withCheckedContinuation { continuation in
            let attached = timeoutSession.attach(continuation: continuation)
            #expect(attached)
            timeoutSession.startOnMainActor()
        }
        timeoutWatchdog.cancel()
        #expect(timeoutResponse.status == .timedOut)
        #expect(timeoutResponse.matches.map(\.item.name) == ["timed_cb.md"])
        #expect(timeoutStub.stopCallCount == 1)
        #expect(timeoutStub.disableUpdatesCount > 0)
        #expect(timeoutStub.disableUpdatesCount == timeoutStub.enableUpdatesCount)
    }

    @Test("QuerySession early-stop never returns .complete when stop() flushes pending removals leaving zero rows")
    @MainActor
    func spotlightEarlyStopFlushedRemovalsNotComplete() async throws {
        let syntheticHome = "/Users/test"
        let pathKey = kMDItemPath as String
        let nameKey = kMDItemDisplayName as String
        let predicate = try #require(NSMetadataSpotlightBackend.buildFilenamePredicate(for: ParsedQuery("gone")))

        let acceptedItems = (0..<100).map { index in
            StubMetadataItem(
                attributes: [
                    pathKey: "\(syntheticHome)/Code/gone_\(index).md",
                    nameKey: "gone_\(index).md",
                ]
            )
        }
        let removingStub = StubMetadataQuery(
            items: acceptedItems,
            startResult: true,
            itemsRevealedOnStop: []
        )
        let session = NSMetadataSpotlightBackend.QuerySession(
            query: ParsedQuery("gone"),
            predicate: predicate,
            limit: 25,
            isFromFilenameQuery: true,
            timeoutSeconds: 2.0,
            homeDirectory: syntheticHome,
            queryFactory: { [weak removingStub] in
                removingStub ?? StubMetadataQuery(items: [], startResult: false)
            }
        )

        let response = await withCheckedContinuation { continuation in
            let attached = session.attach(continuation: continuation)
            #expect(attached)
            session.startOnMainActor()
            session.handleGatheringProgressOnMainActor(
                earlyAcceptedThreshold: 100,
                now: CFAbsoluteTimeGetCurrent() + 0.35
            )
        }
        #expect(removingStub.stopCallCount == 1)
        #expect(removingStub.disableUpdatesCount > 0)
        #expect(removingStub.disableUpdatesCount == removingStub.enableUpdatesCount)
        #expect(response.matches.isEmpty)
        #expect(response.status != .complete)
        #expect(response.status == .partialLimit)
    }

    @Test("QuerySession trailing-edge progress throttle catches rows prepended 30ms after prior check")
    @MainActor
    func spotlightTrailingEdgeProgressThrottle() async throws {
        let syntheticHome = "/Users/test"
        let pathKey = kMDItemPath as String
        let nameKey = kMDItemDisplayName as String
        let predicate = try #require(NSMetadataSpotlightBackend.buildFilenamePredicate(for: ParsedQuery("late")))

        let noiseItems = (0..<200).map { index in
            StubMetadataItem(
                attributes: [
                    pathKey: "\(syntheticHome)/Library/Caches/noise_\(index).plist",
                    nameKey: "noise_\(index).plist",
                ]
            )
        }
        let validItems = (0..<100).map { index in
            StubMetadataItem(
                attributes: [
                    pathKey: "\(syntheticHome)/Code/late_\(index).md",
                    nameKey: "late_\(index).md",
                ]
            )
        }
        let stub = StubMetadataQuery(items: noiseItems, startResult: true)
        let session = NSMetadataSpotlightBackend.QuerySession(
            query: ParsedQuery("late"),
            predicate: predicate,
            limit: 25,
            isFromFilenameQuery: true,
            timeoutSeconds: 1.5,
            homeDirectory: syntheticHome,
            queryFactory: { [weak stub] in
                stub ?? StubMetadataQuery(items: [], startResult: false)
            }
        )

        let watchdog = DispatchWorkItem { [weak session] in
            #expect(Bool(false), "Trailing-edge progress throttle did not complete within 2.0s")
            session?.cancel()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: watchdog)
        let response = await withCheckedContinuation { continuation in
            let attached = session.attach(continuation: continuation)
            #expect(attached)
            session.startOnMainActor()
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 280_000_000)
                NotificationCenter.default.post(
                    name: .NSMetadataQueryGatheringProgress,
                    object: stub
                )
                try? await Task.sleep(nanoseconds: 30_000_000)
                stub.replaceItems(validItems + noiseItems)
                NotificationCenter.default.post(
                    name: .NSMetadataQueryGatheringProgress,
                    object: stub
                )
            }
        }
        watchdog.cancel()
        #expect(response.status == .complete)
        #expect(response.matches.count == 25)
        #expect(stub.stopCallCount == 1)
        #expect(stub.disableUpdatesCount > 0)
        #expect(stub.disableUpdatesCount == stub.enableUpdatesCount)
    }

    @Test("SpotlightTabCoordinator publishes Spotlight filename partial before slow Settings catalog finishes")
    @MainActor
    func spotlightCoordinatorDoesNotBlockOnSlowSettings() async {
        let fnMatch = SearchMatch(
            id: "spotlight:/Users/test/Code/budget.md",
            item: IndexedItem(id: -1, path: "/Users/test/Code/budget.md", name: "budget.md", kind: .file),
            score: 420,
            lexicalScore: 380,
            matchSource: .filename
        )
        let contentMatch = SearchMatch(
            id: "spotlight:/Users/test/Code/notes.md",
            item: IndexedItem(id: -2, path: "/Users/test/Code/notes.md", name: "notes.md", kind: .file),
            score: 210,
            lexicalScore: 0,
            snippet: "Matched in file content",
            matchSource: .fileContent
        )
        let settingMatch = SearchMatch(
            id: "setting:com.apple.BluetoothSettings",
            item: IndexedItem(
                id: -3,
                path: "/System/Library/ExtensionKit/Extensions/Bluetooth.appex",
                name: "Bluetooth",
                kind: .systemSetting
            ),
            score: 600,
            matchSource: .systemSetting,
            actionURL: "x-apple.systempreferences:com.apple.BluetoothSettings"
        )

        let settingsFinished = AtomicFlag(false)
        let contentFinished = AtomicFlag(false)
        let emittedFilenameOnlyBeforeContent = AtomicFlag(false)
        let updates = AtomicArray<SpotlightStreamUpdate>()

        let backend = NSMetadataSpotlightBackend(timeoutSeconds: 2.0) { _, _, _, isFromFilenameQuery in
            if isFromFilenameQuery {
                try? await Task.sleep(nanoseconds: 20_000_000)
                return SpotlightSearchResponse(matches: [fnMatch], status: .complete)
            }
            try? await Task.sleep(nanoseconds: 120_000_000)
            contentFinished.set(true)
            return SpotlightSearchResponse(matches: [contentMatch], status: .complete)
        }

        await SpotlightTabCoordinator.stream(
            query: ParsedQuery("budget"),
            limit: 25,
            searchSettings: {
                try? await Task.sleep(nanoseconds: 180_000_000)
                settingsFinished.set(true)
                return [settingMatch]
            },
            searchSpotlight: { onPartial in
                await backend.searchStreaming(
                    query: ParsedQuery("budget"),
                    limit: 25,
                    onPartial: onPartial
                )
            },
            onUpdate: { update in
                if updates.snapshot().isEmpty
                    && !contentFinished.get()
                    && !settingsFinished.get()
                    && !update.isFinal
                    && update.matches.map(\.id) == [fnMatch.id]
                {
                    emittedFilenameOnlyBeforeContent.set(true)
                }
                updates.append(update)
            }
        )

        let recorded = updates.snapshot()
        #expect(emittedFilenameOnlyBeforeContent.get())
        let finalUpdate = recorded.last
        #expect(finalUpdate?.isFinal == true)
        #expect(finalUpdate?.matches.contains(where: { $0.id == settingMatch.id }) == true)
        #expect(finalUpdate?.matches.contains(where: { $0.id == fnMatch.id }) == true)
        #expect(finalUpdate?.matches.contains(where: { $0.id == contentMatch.id }) == true)
    }

    @Test("SpotlightTabCoordinator delivers zero updates after cancellation while awaiting Settings")
    @MainActor
    func spotlightCoordinatorCancellationSuppressesLateUpdates() async {
        let fnMatch = SearchMatch(
            id: "spotlight:/Users/test/Code/cancel.md",
            item: IndexedItem(id: -10, path: "/Users/test/Code/cancel.md", name: "cancel.md", kind: .file),
            score: 420,
            lexicalScore: 380,
            matchSource: .filename
        )
        let settingMatch = SearchMatch(
            id: "setting:com.apple.NetworkSettings",
            item: IndexedItem(
                id: -11,
                path: "/System/Library/ExtensionKit/Extensions/Network.appex",
                name: "Network",
                kind: .systemSetting
            ),
            score: 600,
            matchSource: .systemSetting
        )
        let updates = AtomicArray<SpotlightStreamUpdate>()

        let streamTask = Task { @MainActor in
            await SpotlightTabCoordinator.stream(
                query: ParsedQuery("cancel"),
                limit: 25,
                searchSettings: {
                    try? await Task.sleep(nanoseconds: 150_000_000)
                    return [settingMatch]
                },
                searchSpotlight: { onPartial in
                    try? await Task.sleep(nanoseconds: 15_000_000)
                    onPartial(SpotlightSearchResponse(matches: [fnMatch], status: .complete))
                    try? await Task.sleep(nanoseconds: 25_000_000)
                    return SpotlightSearchResponse(matches: [fnMatch], status: .complete)
                },
                onUpdate: { update in
                    updates.append(update)
                }
            )
        }

        try? await Task.sleep(nanoseconds: 60_000_000)
        streamTask.cancel()
        let countAtCancel = updates.snapshot().count
        try? await Task.sleep(nanoseconds: 220_000_000)
        await streamTask.value
        #expect(updates.snapshot().count == countAtCancel)
    }

    @Test("QuerySession elapsed-floor retry completes early after a single pre-floor progress notification")
    @MainActor
    func spotlightElapsedFloorTrailingRetry() async throws {
        let syntheticHome = "/Users/test"
        let pathKey = kMDItemPath as String
        let nameKey = kMDItemDisplayName as String
        let predicate = try #require(NSMetadataSpotlightBackend.buildFilenamePredicate(for: ParsedQuery("floor")))
        let validItems = (0..<100).map { index in
            StubMetadataItem(
                attributes: [
                    pathKey: "\(syntheticHome)/Code/floor_\(index).md",
                    nameKey: "floor_\(index).md",
                ]
            )
        }
        let stub = StubMetadataQuery(items: validItems, startResult: true)
        let session = NSMetadataSpotlightBackend.QuerySession(
            query: ParsedQuery("floor"),
            predicate: predicate,
            limit: 25,
            isFromFilenameQuery: true,
            timeoutSeconds: 2.0,
            homeDirectory: syntheticHome,
            queryFactory: { [weak stub] in
                stub ?? StubMetadataQuery(items: [], startResult: false)
            }
        )
        let watchdog = DispatchWorkItem { [weak session] in
            #expect(Bool(false), "Elapsed-floor trailing retry did not fire within 1.5s")
            session?.cancel()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: watchdog)
        let response = await withCheckedContinuation { continuation in
            let attached = session.attach(continuation: continuation)
            #expect(attached)
            session.startOnMainActor()
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 20_000_000)
                NotificationCenter.default.post(
                    name: .NSMetadataQueryGatheringProgress,
                    object: stub
                )
            }
        }
        watchdog.cancel()
        #expect(response.status == .complete)
        #expect(response.matches.count == 25)
        #expect(stub.stopCallCount == 1)
        #expect(stub.disableUpdatesCount > 0)
        #expect(stub.disableUpdatesCount == stub.enableUpdatesCount)
    }

    @Test("QuerySession survives live resultCount shrink and prevents mixed-snapshot premature early stop")
    @MainActor
    func spotlightProgressShrinkAndMixedSnapshotSafety() async throws {
        let syntheticHome = "/Users/test"
        let pathKey = kMDItemPath as String
        let nameKey = kMDItemDisplayName as String
        let predicate = try #require(NSMetadataSpotlightBackend.buildFilenamePredicate(for: ParsedQuery("snap")))

        func makeNoise(_ index: Int) -> StubMetadataItem {
            StubMetadataItem(
                attributes: [
                    pathKey: "\(syntheticHome)/Library/Caches/noise_\(index).plist",
                    nameKey: "noise_\(index).plist",
                ]
            )
        }
        func makeValid(_ index: Int) -> StubMetadataItem {
            StubMetadataItem(
                attributes: [
                    pathKey: "\(syntheticHome)/Code/snap_\(index).md",
                    nameKey: "snap_\(index).md",
                ]
            )
        }

        // 1. Shrinking from 500 -> 1 between chunks must not trap with invalid Range.
        let shrinkInitial = (0..<500).map { makeNoise($0) }
        var shrinkDidMutate = false
        weak var shrinkStubRef: StubMetadataQuery?
        let shrinkStub = StubMetadataQuery(
            items: shrinkInitial,
            startResult: true,
            onResultRead: { idx in
                if idx == 249 && !shrinkDidMutate {
                    shrinkDidMutate = true
                    shrinkStubRef?.replaceItems([makeValid(999)])
                }
            }
        )
        shrinkStubRef = shrinkStub
        let shrinkSession = NSMetadataSpotlightBackend.QuerySession(
            query: ParsedQuery("snap"),
            predicate: predicate,
            limit: 25,
            isFromFilenameQuery: true,
            timeoutSeconds: 0.2,
            homeDirectory: syntheticHome,
            queryFactory: { [weak shrinkStub] in
                shrinkStub ?? StubMetadataQuery(items: [], startResult: false)
            }
        )
        let shrinkWatchdog = DispatchWorkItem { [weak shrinkSession] in
            #expect(Bool(false), "Shrink snapshot session did not complete within 2.0s")
            shrinkSession?.cancel()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: shrinkWatchdog)
        let shrinkResponse = await withCheckedContinuation { continuation in
            let attached = shrinkSession.attach(continuation: continuation)
            #expect(attached)
            shrinkSession.startOnMainActor()
            shrinkSession.handleGatheringProgressOnMainActor(
                earlyAcceptedThreshold: 100,
                now: CFAbsoluteTimeGetCurrent() + 0.35
            )
        }
        shrinkWatchdog.cancel()
        #expect(shrinkDidMutate)
        #expect(shrinkResponse.status == .timedOut)
        #expect(shrinkResponse.matches.map(\.item.name) == ["snap_999.md"])
        #expect(shrinkStub.disableUpdatesCount > 0)
        #expect(shrinkStub.disableUpdatesCount == shrinkStub.enableUpdatesCount)

        // 2. Replacing 99 accepted rows with noise + 1 new hit between chunks must not trigger premature .partialLimit.
        let mixedInitial = (0..<99).map { makeValid($0) } + (99..<500).map { makeNoise($0) }
        var mixedDidMutate = false
        weak var mixedStubRef: StubMetadataQuery?
        let mixedStub = StubMetadataQuery(
            items: mixedInitial,
            startResult: true,
            onResultRead: { idx in
                if idx == 249 && !mixedDidMutate {
                    mixedDidMutate = true
                    var replaced = (0..<500).map { makeNoise($0) }
                    replaced[250] = makeValid(777)
                    mixedStubRef?.replaceItems(replaced)
                }
            }
        )
        mixedStubRef = mixedStub
        let mixedSession = NSMetadataSpotlightBackend.QuerySession(
            query: ParsedQuery("snap"),
            predicate: predicate,
            limit: 25,
            isFromFilenameQuery: true,
            timeoutSeconds: 1.5,
            homeDirectory: syntheticHome,
            queryFactory: { [weak mixedStub] in
                mixedStub ?? StubMetadataQuery(items: [], startResult: false)
            }
        )
        let mixedWatchdog = DispatchWorkItem { [weak mixedSession] in
            #expect(Bool(false), "Mixed snapshot session did not complete within 2.0s")
            mixedSession?.cancel()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: mixedWatchdog)
        let mixedResponse = await withCheckedContinuation { continuation in
            let attached = mixedSession.attach(continuation: continuation)
            #expect(attached)
            mixedSession.startOnMainActor()
            mixedSession.handleGatheringProgressOnMainActor(
                earlyAcceptedThreshold: 100,
                now: CFAbsoluteTimeGetCurrent() + 0.35
            )
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 100_000_000)
                // Must still be gathering (no premature early stop!).
                #expect(mixedStub.stopCallCount == 0)
                NotificationCenter.default.post(
                    name: .NSMetadataQueryDidFinishGathering,
                    object: mixedStub
                )
            }
        }
        mixedWatchdog.cancel()
        #expect(mixedDidMutate)
        #expect(mixedResponse.status == .complete)
        #expect(mixedResponse.matches.map(\.item.name) == ["snap_777.md"])
        #expect(mixedStub.disableUpdatesCount > 0)
        #expect(mixedStub.disableUpdatesCount == mixedStub.enableUpdatesCount)
    }

    @Test("QuerySession propagates isFromFilenameQuery provenance into matchSource")
    @MainActor
    func spotlightSessionPropagatesFilenameProvenance() async throws {
        let syntheticHome = "/Users/test"
        let pathKey = kMDItemPath as String
        let nameKey = kMDItemDisplayName as String
        let predicate = try #require(NSMetadataSpotlightBackend.buildFilenamePredicate(for: ParsedQuery("cafe")))
        let aliasItem = StubMetadataItem(
            attributes: [
                pathKey: "\(syntheticHome)/Documents/unrelated_alias.pdf",
                nameKey: "unrelated_alias.pdf",
            ]
        )

        let fnStub = StubMetadataQuery(items: [aliasItem], startResult: true)
        let fnSession = NSMetadataSpotlightBackend.QuerySession(
            query: ParsedQuery("cafe"),
            predicate: predicate,
            limit: 10,
            isFromFilenameQuery: true,
            timeoutSeconds: 1.5,
            homeDirectory: syntheticHome,
            queryFactory: { [weak fnStub] in
                fnStub ?? StubMetadataQuery(items: [], startResult: false)
            }
        )
        let fnResponse = await withCheckedContinuation { continuation in
            let attached = fnSession.attach(continuation: continuation)
            #expect(attached)
            fnSession.startOnMainActor()
            fnSession.completeOnMainActor(status: .complete, collectResults: true)
        }
        #expect(fnResponse.matches.count == 1)
        #expect(fnResponse.matches[0].matchSource == .filename)
        #expect(fnResponse.matches[0].snippet == nil)
        #expect(fnStub.disableUpdatesCount > 0)
        #expect(fnStub.disableUpdatesCount == fnStub.enableUpdatesCount)

        let ctStub = StubMetadataQuery(items: [aliasItem], startResult: true)
        let ctSession = NSMetadataSpotlightBackend.QuerySession(
            query: ParsedQuery("cafe"),
            predicate: predicate,
            limit: 10,
            isFromFilenameQuery: false,
            timeoutSeconds: 1.5,
            homeDirectory: syntheticHome,
            queryFactory: { [weak ctStub] in
                ctStub ?? StubMetadataQuery(items: [], startResult: false)
            }
        )
        let ctResponse = await withCheckedContinuation { continuation in
            let attached = ctSession.attach(continuation: continuation)
            #expect(attached)
            ctSession.startOnMainActor()
            ctSession.completeOnMainActor(status: .complete, collectResults: true)
        }
        #expect(ctResponse.matches.count == 1)
        #expect(ctResponse.matches[0].matchSource == .fileContent)
        #expect(ctResponse.matches[0].snippet != nil)
        #expect(ctStub.disableUpdatesCount > 0)
        #expect(ctStub.disableUpdatesCount == ctStub.enableUpdatesCount)
    }

    @Test("QuerySession chunks 25,000 excluded .build rows so queued main-actor cancellation preempts promptly")
    @MainActor
    func spotlightChunkedScanYieldsForMainActorCancellation() async throws {
        let syntheticHome = "/Users/test"
        let pathKey = kMDItemPath as String
        let nameKey = kMDItemDisplayName as String
        let predicate = try #require(NSMetadataSpotlightBackend.buildFilenamePredicate(for: ParsedQuery("build")))

        let buildNoise = (0..<25_000).map { index in
            StubMetadataItem(
                attributes: [
                    pathKey: "\(syntheticHome)/repo/.build/debug/file_\(index).o",
                    nameKey: "file_\(index).o",
                ]
            )
        }

        // 1. Extraction scan yields between chunks so queued cancellation stops early.
        let extractStub = StubMetadataQuery(items: buildNoise, startResult: true)
        let extractSession = NSMetadataSpotlightBackend.QuerySession(
            query: ParsedQuery("build"),
            predicate: predicate,
            limit: 25,
            isFromFilenameQuery: true,
            timeoutSeconds: 5.0,
            homeDirectory: syntheticHome,
            queryFactory: { [weak extractStub] in
                extractStub ?? StubMetadataQuery(items: [], startResult: false)
            }
        )

        let clock = ContinuousClock()
        var cancelLatencyMs = Double.infinity
        let extractResponse = await withCheckedContinuation { continuation in
            let attached = extractSession.attach(continuation: continuation)
            #expect(attached)
            extractSession.startOnMainActor()
            let t0 = clock.now
            Task { @MainActor in
                let d = t0.duration(to: clock.now)
                cancelLatencyMs = Double(d.components.seconds) * 1_000.0
                    + Double(d.components.attoseconds) / 1_000_000_000_000_000.0
                extractSession.cancel()
            }
            extractSession.completeOnMainActor(status: .complete, collectResults: true)
        }
        #expect(extractResponse.status == .cancelled)
        #expect(extractStub.resultReadCount <= 1_000)
        #expect(cancelLatencyMs < 2_000.0)
        #expect(extractStub.disableUpdatesCount > 0)
        #expect(extractStub.disableUpdatesCount == extractStub.enableUpdatesCount)

        // 2. Progress scan also yields between chunks so queued cancellation stops early.
        let progressStub = StubMetadataQuery(items: buildNoise, startResult: true)
        let progressSession = NSMetadataSpotlightBackend.QuerySession(
            query: ParsedQuery("build"),
            predicate: predicate,
            limit: 25,
            isFromFilenameQuery: true,
            timeoutSeconds: 5.0,
            homeDirectory: syntheticHome,
            queryFactory: { [weak progressStub] in
                progressStub ?? StubMetadataQuery(items: [], startResult: false)
            }
        )
        var progressCancelMs = Double.infinity
        let progressResponse = await withCheckedContinuation { continuation in
            let attached = progressSession.attach(continuation: continuation)
            #expect(attached)
            progressSession.startOnMainActor()
            let t0 = clock.now
            Task { @MainActor in
                let d = t0.duration(to: clock.now)
                progressCancelMs = Double(d.components.seconds) * 1_000.0
                    + Double(d.components.attoseconds) / 1_000_000_000_000_000.0
                progressSession.cancel()
            }
            progressSession.handleGatheringProgressOnMainActor(
                earlyAcceptedThreshold: 100,
                now: CFAbsoluteTimeGetCurrent() + 0.35
            )
        }
        #expect(progressResponse.status == .cancelled)
        #expect(progressStub.resultReadCount <= 1_000)
        #expect(progressCancelMs < 2_000.0)
        #expect(progressStub.disableUpdatesCount > 0)
        #expect(progressStub.disableUpdatesCount == progressStub.enableUpdatesCount)
    }

    @Test("rankSpotlightCandidates ranks diacritic café.pdf and filename-provenance hits above 25 content hits")
    func spotlightDiacriticCafeAndFilenameProvenance() {
        let syntheticHome = "/Users/test"
        let now: TimeInterval = 1_760_000_000
        let contentHits: [SpotlightCandidate] = (0..<25).map { index in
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

        // 1. "cafe" -> "café.pdf" must score as folded exact stem match, NOT fuzzy typo 190.025.
        let cafeResults = NSMetadataSpotlightBackend.rankSpotlightCandidates(
            contentHits + [
                SpotlightCandidate(
                    path: "\(syntheticHome)/Documents/café.pdf",
                    displayName: "café.pdf",
                    kind: .file,
                    modifiedAt: now - 86_400,
                    kindLabel: "PDF Document",
                    contentRelevance: 0.0,
                    isFromFilenameQuery: false
                ),
            ],
            query: ParsedQuery("cafe"),
            limit: 25,
            homeDirectory: syntheticHome,
            now: now
        )
        #expect(cafeResults.count == 25)
        #expect(cafeResults[0].item.name == "café.pdf")
        #expect(cafeResults[0].matchSource == .filename)
        #expect(cafeResults[0].snippet == nil)
        #expect(cafeResults[0].score > cafeResults[1].score)

        // 2. Non-matching alias with isFromFilenameQuery: true must still outrank 25 content hits.
        let provenanceResults = NSMetadataSpotlightBackend.rankSpotlightCandidates(
            contentHits + [
                SpotlightCandidate(
                    path: "\(syntheticHome)/Documents/unrelated_alias.pdf",
                    displayName: "unrelated_alias.pdf",
                    kind: .file,
                    modifiedAt: now - 86_400,
                    kindLabel: "PDF Document",
                    contentRelevance: 0.0,
                    isFromFilenameQuery: true
                ),
            ],
            query: ParsedQuery("cafe"),
            limit: 25,
            homeDirectory: syntheticHome,
            now: now
        )
        #expect(provenanceResults.count == 25)
        #expect(provenanceResults[0].item.name == "unrelated_alias.pdf")
        #expect(provenanceResults[0].matchSource == .filename)
        #expect(provenanceResults[0].snippet == nil)
        #expect(provenanceResults[0].score > provenanceResults[1].score)

        // 3. Literal ASCII "cafe", "cafe.pdf", and "cafeteria.pdf" must each rank #1 against 25 accented equivalents.
        let accentedExactName = (0..<25).map { index in
            SpotlightCandidate(
                path: "\(syntheticHome)/Documents/dir_\(index)/café",
                displayName: "café",
                kind: .file,
                modifiedAt: now,
                kindLabel: "Document",
                contentRelevance: 0.0,
                isFromFilenameQuery: true
            )
        }
        let exactNameResults = NSMetadataSpotlightBackend.rankSpotlightCandidates(
            accentedExactName + [
                SpotlightCandidate(
                    path: "\(syntheticHome)/Documents/dir_literal/cafe",
                    displayName: "cafe",
                    kind: .file,
                    modifiedAt: now,
                    kindLabel: "Document",
                    contentRelevance: 0.0,
                    isFromFilenameQuery: true
                ),
            ],
            query: ParsedQuery("cafe"),
            limit: 26,
            homeDirectory: syntheticHome,
            now: now
        )
        #expect(exactNameResults[0].item.name == "cafe")

        let accentedExactStem = (0..<25).map { index in
            SpotlightCandidate(
                path: "\(syntheticHome)/Documents/dir_\(index)/café.pdf",
                displayName: "café.pdf",
                kind: .file,
                modifiedAt: now,
                kindLabel: "PDF Document",
                contentRelevance: 0.0,
                isFromFilenameQuery: true
            )
        }
        let exactStemResults = NSMetadataSpotlightBackend.rankSpotlightCandidates(
            accentedExactStem + [
                SpotlightCandidate(
                    path: "\(syntheticHome)/Documents/dir_literal/cafe.pdf",
                    displayName: "cafe.pdf",
                    kind: .file,
                    modifiedAt: now,
                    kindLabel: "PDF Document",
                    contentRelevance: 0.0,
                    isFromFilenameQuery: true
                ),
            ],
            query: ParsedQuery("cafe"),
            limit: 26,
            homeDirectory: syntheticHome,
            now: now
        )
        #expect(exactStemResults[0].item.name == "cafe.pdf")

        let accentedPrefix = (0..<25).map { index in
            SpotlightCandidate(
                path: "\(syntheticHome)/Documents/dir_\(index)/café_\(index).pdf",
                displayName: "café_\(index).pdf",
                kind: .file,
                modifiedAt: now,
                kindLabel: "PDF Document",
                contentRelevance: 0.0,
                isFromFilenameQuery: true
            )
        }
        let prefixResults = NSMetadataSpotlightBackend.rankSpotlightCandidates(
            accentedPrefix + [
                SpotlightCandidate(
                    path: "\(syntheticHome)/Documents/dir_literal/cafeteria.pdf",
                    displayName: "cafeteria.pdf",
                    kind: .file,
                    modifiedAt: now,
                    kindLabel: "PDF Document",
                    contentRelevance: 0.0,
                    isFromFilenameQuery: true
                ),
            ],
            query: ParsedQuery("cafe"),
            limit: 26,
            homeDirectory: syntheticHome,
            now: now
        )
        #expect(prefixResults[0].item.name == "cafeteria.pdf")
    }

    @Test("rankSpotlightCandidates applies multi-token filename coverage scoring independently of fuzzy match")
    func spotlightMultiTokenFilenameCoverageScoring() {
        let syntheticHome = "/Users/test"
        let sharedTimestamp: TimeInterval = 1_760_000_000

        // Query has 3 terms; "gamma" is absent from both paths so FuzzyMatcher returns nil for both.
        // Reverse alphabetical names ensure alphabetical tie-breaking fails if coverage boost is removed.
        let results = NSMetadataSpotlightBackend.rankSpotlightCandidates(
            [
                SpotlightCandidate(
                    path: "\(syntheticHome)/Documents/alpha/a_doc.pdf",
                    displayName: "a_doc.pdf",
                    kind: .file,
                    modifiedAt: sharedTimestamp,
                    lastUsedAt: 0,
                    kindLabel: "PDF Document",
                    contentRelevance: 0,
                    isFromFilenameQuery: true
                ),
                SpotlightCandidate(
                    path: "\(syntheticHome)/Documents/misc/z_alpha_beta.pdf",
                    displayName: "z_alpha_beta.pdf",
                    kind: .file,
                    modifiedAt: sharedTimestamp,
                    lastUsedAt: 0,
                    kindLabel: "PDF Document",
                    contentRelevance: 0,
                    isFromFilenameQuery: true
                ),
            ],
            query: ParsedQuery("alpha beta gamma"),
            limit: 10,
            homeDirectory: syntheticHome,
            now: sharedTimestamp + 3_600
        )

        #expect(results.count == 2)
        #expect(results.map(\.item.name) == ["z_alpha_beta.pdf", "a_doc.pdf"])
        #expect(results[0].score > results[1].score)
    }

    @Test("NSMetadataSpotlightBackend.searchWithStatus preserves merged non-cancelled partial and failure statuses")
    func spotlightSearchWithStatusPreservesMergedStatuses() async {
        let pairs: [(SpotlightBackendStatus, SpotlightBackendStatus, SpotlightBackendStatus)] = [
            (.complete, .partialLimit, .partialLimit),
            (.complete, .timedOut, .partialTimeout),
            (.timedOut, .timedOut, .timedOut),
            (.complete, .unavailable, .partialUnavailable),
            (.unavailable, .unavailable, .unavailable),
        ]

        for (fnStatus, ctStatus, expected) in pairs {
            let backend = NSMetadataSpotlightBackend(timeoutSeconds: 2.0) { _, _, _, isFromFilenameQuery in
                SpotlightSearchResponse(
                    matches: [],
                    status: isFromFilenameQuery ? fnStatus : ctStatus
                )
            }
            let response = await backend.searchWithStatus(
                query: ParsedQuery("report"),
                limit: 25
            )
            #expect(response.status == expected)
        }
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

        // 6. While loading a settings-only query, footer must never attribute loading to mds.
        let skippedLoadingEmpty = SpotlightFooterFormatter.rightText(
            matches: [],
            elapsedMilliseconds: 0,
            status: .skipped,
            isSearching: true,
            hasQuery: true
        )
        #expect(skippedLoadingEmpty.contains("settings"))
        #expect(!skippedLoadingEmpty.contains("mds"))

        let skippedLoadingWithMatches = SpotlightFooterFormatter.rightText(
            matches: settingsMatches,
            elapsedMilliseconds: 1.5,
            status: .skipped,
            isSearching: true,
            hasQuery: true
        )
        #expect(skippedLoadingWithMatches.contains("settings"))
        #expect(!skippedLoadingWithMatches.contains("mds"))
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
