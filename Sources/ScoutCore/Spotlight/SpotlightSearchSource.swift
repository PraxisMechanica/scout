import CoreServices
import Foundation

// MARK: - External Launcher Catalog & Search Tab Model

public struct ExternalLauncher: Sendable, Hashable, Identifiable {
    public let id: String
    public let displayName: String
    public let bundleIdentifiers: [String]
    /// Bundle filenames relative to `/Applications` or `~/Applications` (e.g. `"Raycast.app"`).
    public let fallbackAppPaths: [String]

    public init(
        id: String,
        displayName: String,
        bundleIdentifiers: [String],
        fallbackAppPaths: [String]
    ) {
        self.id = id
        self.displayName = displayName
        self.bundleIdentifiers = bundleIdentifiers
        self.fallbackAppPaths = fallbackAppPaths
    }

    public static let knownMacOSLaunchers: [ExternalLauncher] = [
        ExternalLauncher(
            id: "raycast",
            displayName: "Raycast",
            bundleIdentifiers: ["com.raycast.macos"],
            fallbackAppPaths: ["Raycast.app"]
        ),
        ExternalLauncher(
            id: "alfred",
            displayName: "Alfred",
            bundleIdentifiers: [
                "com.runningwithcrayons.Alfred",
                "com.runningwithcrayons.Alfred-3",
            ],
            fallbackAppPaths: ["Alfred 5.app", "Alfred 4.app", "Alfred.app"]
        ),
        ExternalLauncher(
            id: "launchbar",
            displayName: "LaunchBar",
            bundleIdentifiers: ["at.obdev.LaunchBar"],
            fallbackAppPaths: ["LaunchBar.app"]
        ),
        ExternalLauncher(
            id: "monarch",
            displayName: "Monarch",
            bundleIdentifiers: ["com.monarchlauncher.Monarch"],
            fallbackAppPaths: ["Monarch.app"]
        ),
        ExternalLauncher(
            id: "quicksilver",
            displayName: "Quicksilver",
            bundleIdentifiers: ["com.blacktree.Quicksilver"],
            fallbackAppPaths: ["Quicksilver.app"]
        ),
        ExternalLauncher(
            id: "sol",
            displayName: "Sol",
            bundleIdentifiers: ["com.ospfranco.sol"],
            fallbackAppPaths: ["Sol.app"]
        ),
    ]
}

public enum SearchTab: Sendable, Hashable, Identifiable {
    case scout
    case spotlight
    case external(ExternalLauncher)

    public var id: String {
        switch self {
        case .scout:
            return "scout"
        case .spotlight:
            return "spotlight"
        case let .external(launcher):
            return "external:\(launcher.id)"
        }
    }

    public var displayName: String {
        switch self {
        case .scout:
            return "Scout"
        case .spotlight:
            return "Spotlight"
        case let .external(launcher):
            return launcher.displayName
        }
    }

    public var isExternal: Bool {
        if case .external = self {
            return true
        }
        return false
    }
}

public protocol LauncherAvailabilityChecking: Sendable {
    func installedURL(for launcher: ExternalLauncher) -> URL?
}

public struct InstalledLauncherRegistry: Sendable {
    public let catalog: [ExternalLauncher]

    public init(catalog: [ExternalLauncher] = ExternalLauncher.knownMacOSLaunchers) {
        self.catalog = catalog
    }

    public func installedLaunchers(using checker: any LauncherAvailabilityChecking) -> [ExternalLauncher] {
        catalog.filter { checker.installedURL(for: $0) != nil }
    }

    public func availableTabs(using checker: any LauncherAvailabilityChecking) -> [SearchTab] {
        var tabs: [SearchTab] = [.scout, .spotlight]
        for launcher in installedLaunchers(using: checker) {
            tabs.append(.external(launcher))
        }
        return tabs
    }
}

// MARK: - Backend Port

public protocol SpotlightMetadataBackend: Sendable {
    func search(query: ParsedQuery, limit: Int) async -> [SearchMatch]
}

// MARK: - Production macOS NSMetadataQuery Adapter

public struct SpotlightCandidate: Sendable, Hashable {
    public let path: String
    public let displayName: String
    public let kind: ItemKind
    public let modifiedAt: TimeInterval
    public let size: Int64
    public let kindLabel: String
    public let contentRelevance: Double

    public init(
        path: String,
        displayName: String,
        kind: ItemKind,
        modifiedAt: TimeInterval = 0,
        size: Int64 = 0,
        kindLabel: String = "",
        contentRelevance: Double = 0
    ) {
        self.path = path
        self.displayName = displayName
        self.kind = kind
        self.modifiedAt = modifiedAt
        self.size = size
        self.kindLabel = kindLabel
        self.contentRelevance = contentRelevance
    }
}

public final class NSMetadataSpotlightBackend: SpotlightMetadataBackend, @unchecked Sendable {
    public let timeoutSeconds: TimeInterval

    private static let defaultSearchScopes: [String] = [
        NSMetadataQueryUserHomeScope,
        "/Applications",
        "/System/Applications",
    ]

    private static let allowedLibraryPrefixes: [String] = [
        "/Library/Mail/",
        "/Library/Mobile Documents/",
        "/Library/CloudStorage/",
    ]

    private static let excludedPathSegments: [String] = [
        "/node_modules/",
        "/__pycache__/",
        "/target/debug/",
        "/target/release/",
    ]

    private static let applicationContentType = "com.apple.application-bundle"
    private static let folderContentType = "public.folder"

    public init(timeoutSeconds: TimeInterval = 0.65) {
        self.timeoutSeconds = timeoutSeconds
    }

    public static func isNoisePath(_ path: String) -> Bool {
        guard !path.isEmpty else { return true }

        // Exclude internal macOS / browser / app support noise under `/Library/`
        // while keeping user-facing Library locations.
        if let libraryRange = path.range(of: "/Library/") {
            let fromLibrary = path[libraryRange.lowerBound...]
            let isAllowed = allowedLibraryPrefixes.contains { fromLibrary.hasPrefix($0) }
            if !isAllowed {
                return true
            }
        }

        for segment in excludedPathSegments where path.contains(segment) {
            return true
        }

        // Exclude paths containing hidden dot-directory segments (e.g. `/.git/`,
        // `/.cache/`, `/.venv/`, `/.hermes/`) while keeping regular dotfiles like `~/.zshrc`.
        let components = path.split(separator: "/")
        if components.count > 1 {
            for component in components.dropLast() where component.hasPrefix(".") && component.count > 1 {
                return true
            }
        }

        return false
    }

    public static func rankSpotlightCandidates(
        _ candidates: [SpotlightCandidate],
        query: ParsedQuery,
        limit: Int
    ) -> [SearchMatch] {
        guard limit > 0, !candidates.isEmpty else { return [] }

        let prepared = FuzzyMatcher.prepare(query)
        var matches: [SearchMatch] = []
        matches.reserveCapacity(min(candidates.count, max(limit * 4, 64)))
        var seenPaths: Set<String> = []

        for candidate in candidates {
            let path = candidate.path
            guard !path.isEmpty, !isNoisePath(path) else { continue }
            guard seenPaths.insert(path).inserted else { continue }

            let trimmedName = candidate.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayName = trimmedName.isEmpty ? (path as NSString).lastPathComponent : trimmedName
            let kindLabel = candidate.kindLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawRelevance = candidate.contentRelevance.isFinite ? candidate.contentRelevance : 0
            let relevance = min(1.0, max(0.0, rawRelevance))

            let item = IndexedItem(
                id: stableNegativeID(for: "spotlight:\(path)"),
                path: path,
                name: displayName,
                kind: candidate.kind,
                modifiedAt: candidate.modifiedAt,
                size: candidate.size
            )

            let fuzzy = FuzzyMatcher.score(prepared: prepared, item: item)
            let matchedInName = fuzzy.map { !$0.matchedRanges.isEmpty } ?? false

            let matchSource: MatchSource
            let matchedRanges: [MatchedRange]
            let snippet: String?
            let score: Double
            let lexicalScore: Double

            if matchedInName, let fuzzy {
                matchSource = candidate.kind == .application ? .application : .filename
                matchedRanges = fuzzy.matchedRanges
                snippet = nil
                score = fuzzy.score + (candidate.kind == .application ? 180.0 : 40.0) + relevance * 60.0
                lexicalScore = fuzzy.score
            } else {
                matchSource = .fileContent
                matchedRanges = []
                snippet = contentKindDescription(kindLabel: kindLabel)
                score = min(fuzzy?.score ?? 0, 260.0) + 120.0 + relevance * 120.0
                lexicalScore = fuzzy?.score ?? 0
            }

            matches.append(
                SearchMatch(
                    id: "spotlight:\(path)",
                    item: item,
                    score: score,
                    lexicalScore: lexicalScore,
                    semanticScore: 0,
                    frecencyScore: 0,
                    matchedRanges: matchedRanges,
                    snippet: snippet,
                    matchSource: matchSource
                )
            )
        }

        matches.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.lexicalScore != rhs.lexicalScore { return lhs.lexicalScore > rhs.lexicalScore }
            if lhs.item.modifiedAt != rhs.item.modifiedAt { return lhs.item.modifiedAt > rhs.item.modifiedAt }
            let nameCmp = lhs.item.name.localizedCaseInsensitiveCompare(rhs.item.name)
            if nameCmp != .orderedSame { return nameCmp == .orderedAscending }
            return lhs.id < rhs.id
        }

        if matches.count > limit {
            return Array(matches.prefix(limit))
        }
        return matches
    }

    public static func buildPredicate(for query: ParsedQuery) -> NSPredicate? {
        let trimmed = query.trimmed
        guard !trimmed.isEmpty else { return nil }

        let terms = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else { return nil }

        var subpredicates: [NSPredicate] = []
        subpredicates.reserveCapacity(terms.count + 2)

        let displayNameKey = kMDItemDisplayName as String
        let textContentKey = kMDItemTextContent as String

        for term in terms {
            let escaped = escapeLikeTerm(term)
            let pattern = "*\(escaped)*"
            let namePredicate = NSPredicate(format: "%K LIKE[cd] %@", displayNameKey, pattern)
            let contentPredicate = NSPredicate(format: "%K LIKE[cd] %@", textContentKey, pattern)
            subpredicates.append(
                NSCompoundPredicate(orPredicateWithSubpredicates: [namePredicate, contentPredicate])
            )
        }

        let contentTypeTreeKey = kMDItemContentTypeTree as String
        switch query.kindFilter {
        case .application:
            subpredicates.append(
                NSPredicate(format: "%K == %@", contentTypeTreeKey, applicationContentType)
            )
        case .folder:
            subpredicates.append(
                NSPredicate(format: "%K == %@", contentTypeTreeKey, folderContentType)
            )
        case .file:
            let notFolder = NSCompoundPredicate(
                notPredicateWithSubpredicate: NSPredicate(
                    format: "%K == %@",
                    contentTypeTreeKey,
                    folderContentType
                )
            )
            let notApp = NSCompoundPredicate(
                notPredicateWithSubpredicate: NSPredicate(
                    format: "%K == %@",
                    contentTypeTreeKey,
                    applicationContentType
                )
            )
            subpredicates.append(notFolder)
            subpredicates.append(notApp)
        case .systemSetting:
            return nil
        case nil:
            break
        }

        if subpredicates.count == 1 {
            return subpredicates[0]
        }
        return NSCompoundPredicate(andPredicateWithSubpredicates: subpredicates)
    }

    static func escapeLikeTerm(_ term: String) -> String {
        var escaped = ""
        escaped.reserveCapacity(term.utf8.count)
        for char in term {
            switch char {
            case "\\", "\"", "*", "?":
                escaped.append("\\")
                escaped.append(char)
            default:
                escaped.append(char)
            }
        }
        return escaped
    }

    public func search(query: ParsedQuery, limit: Int) async -> [SearchMatch] {
        guard limit > 0, !Task.isCancelled, let predicate = Self.buildPredicate(for: query) else {
            return []
        }

        let session = QuerySession(
            query: query,
            predicate: predicate,
            limit: limit,
            timeoutSeconds: timeoutSeconds
        )

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if session.attach(continuation: continuation) {
                    Task { @MainActor in
                        session.startOnMainActor()
                    }
                }
            }
        } onCancel: {
            session.cancel()
        }
    }

    fileprivate static func mapMetadataItems(
        from metadataQuery: NSMetadataQuery,
        query: ParsedQuery,
        limit: Int
    ) -> [SearchMatch] {
        let count = metadataQuery.resultCount
        guard count > 0, limit > 0 else { return [] }

        let maxScan = min(count, max(limit * 20, 400))

        let pathKey = kMDItemPath as String
        let displayNameKey = kMDItemDisplayName as String
        let contentTypeTreeKey = kMDItemContentTypeTree as String
        let modifiedDateKey = kMDItemFSContentChangeDate as String
        let sizeKey = kMDItemFSSize as String
        let kindKey = kMDItemKind as String
        let relevanceKey = NSMetadataQueryResultContentRelevanceAttribute

        var candidates: [SpotlightCandidate] = []
        candidates.reserveCapacity(min(maxScan, max(limit * 4, 64)))
        var seenPaths: Set<String> = []

        for index in 0..<maxScan {
            guard let mdItem = metadataQuery.result(at: index) as? NSMetadataItem else {
                continue
            }
            guard let path = mdItem.value(forAttribute: pathKey) as? String,
                  !path.isEmpty,
                  !isNoisePath(path)
            else {
                continue
            }
            guard seenPaths.insert(path).inserted else {
                continue
            }

            let rawDisplayName = (mdItem.value(forAttribute: displayNameKey) as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let displayName: String
            if let rawDisplayName, !rawDisplayName.isEmpty {
                displayName = rawDisplayName
            } else {
                displayName = (path as NSString).lastPathComponent
            }

            let contentTypes = (mdItem.value(forAttribute: contentTypeTreeKey) as? [String]) ?? []
            let kind = classifyKind(contentTypes: contentTypes)

            let modifiedDate = mdItem.value(forAttribute: modifiedDateKey) as? Date
            let modifiedAt = modifiedDate?.timeIntervalSince1970 ?? 0
            let size = (mdItem.value(forAttribute: sizeKey) as? NSNumber)?.int64Value ?? 0
            let kindLabel = (mdItem.value(forAttribute: kindKey) as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let relevance = (mdItem.value(forAttribute: relevanceKey) as? NSNumber)?.doubleValue ?? 0

            candidates.append(
                SpotlightCandidate(
                    path: path,
                    displayName: displayName,
                    kind: kind,
                    modifiedAt: modifiedAt,
                    size: size,
                    kindLabel: kindLabel,
                    contentRelevance: relevance
                )
            )
        }

        return rankSpotlightCandidates(candidates, query: query, limit: limit)
    }

    private static func classifyKind(contentTypes: [String]) -> ItemKind {
        if contentTypes.contains(applicationContentType) {
            return .application
        }
        if contentTypes.contains(folderContentType) {
            return .folder
        }
        return .file
    }

    private static func contentKindDescription(kindLabel: String) -> String {
        if !kindLabel.isEmpty {
            return "Matched in file content · \(kindLabel)"
        }
        return "Matched in Spotlight metadata"
    }

    private final class QuerySession: @unchecked Sendable {
        private let query: ParsedQuery
        private let predicate: NSPredicate
        private let limit: Int
        private let timeoutSeconds: TimeInterval

        private let lock = NSLock()
        private var continuation: CheckedContinuation<[SearchMatch], Never>?
        private var resumed = false
        private var cancelled = false
        private var startedOnMain = false
        private var cleanedUpOnMain = false

        // Accessed exclusively on the main actor.
        private var metadataQuery: NSMetadataQuery?
        private var finishObserver: NSObjectProtocol?
        private var progressObserver: NSObjectProtocol?
        private var startTime: CFAbsoluteTime = 0
        private var timeoutWorkItem: DispatchWorkItem?

        init(
            query: ParsedQuery,
            predicate: NSPredicate,
            limit: Int,
            timeoutSeconds: TimeInterval
        ) {
            self.query = query
            self.predicate = predicate
            self.limit = limit
            self.timeoutSeconds = max(0, timeoutSeconds)
        }

        func attach(continuation: CheckedContinuation<[SearchMatch], Never>) -> Bool {
            lock.lock()
            if resumed || cancelled {
                let shouldResume = !resumed
                resumed = true
                lock.unlock()
                if shouldResume {
                    continuation.resume(returning: [])
                }
                return false
            }
            self.continuation = continuation
            lock.unlock()
            return true
        }

        @MainActor
        func startOnMainActor() {
            lock.lock()
            if resumed || cancelled || startedOnMain {
                lock.unlock()
                return
            }
            startedOnMain = true
            lock.unlock()

            let mdQuery = NSMetadataQuery()
            mdQuery.predicate = predicate
            mdQuery.searchScopes = NSMetadataSpotlightBackend.defaultSearchScopes
            mdQuery.sortDescriptors = [
                NSSortDescriptor(key: NSMetadataQueryResultContentRelevanceAttribute, ascending: false),
                NSSortDescriptor(key: kMDItemLastUsedDate as String, ascending: false),
            ]

            metadataQuery = mdQuery
            startTime = CFAbsoluteTimeGetCurrent()

            let earlyResultThreshold = max(limit * 16, 250)
            let progressObs = NotificationCenter.default.addObserver(
                forName: .NSMetadataQueryGatheringProgress,
                object: mdQuery,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    guard let self, let activeQuery = self.metadataQuery else { return }
                    let elapsed = CFAbsoluteTimeGetCurrent() - self.startTime
                    if activeQuery.resultCount >= earlyResultThreshold && elapsed >= 0.20 {
                        self.completeOnMainActor(collectResults: true)
                    }
                }
            }
            progressObserver = progressObs

            let observer = NotificationCenter.default.addObserver(
                forName: .NSMetadataQueryDidFinishGathering,
                object: mdQuery,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.completeOnMainActor(collectResults: true)
                }
            }
            finishObserver = observer

            let workItem = DispatchWorkItem { [weak self] in
                Task { @MainActor in
                    self?.completeOnMainActor(collectResults: true)
                }
            }
            timeoutWorkItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + timeoutSeconds, execute: workItem)

            if !mdQuery.start() {
                completeOnMainActor(collectResults: false)
            }
        }

        func cancel() {
            lock.lock()
            cancelled = true
            let shouldResumeNow = !resumed
            let cont = shouldResumeNow ? continuation : nil
            if shouldResumeNow {
                resumed = true
                continuation = nil
            }
            let needsMainCleanup = startedOnMain && !cleanedUpOnMain
            lock.unlock()

            if needsMainCleanup {
                Task { @MainActor in
                    self.teardownOnMainActor()
                }
            }

            cont?.resume(returning: [])
        }

        @MainActor
        private func completeOnMainActor(collectResults: Bool) {
            lock.lock()
            if resumed || cancelled {
                lock.unlock()
                teardownOnMainActor()
                return
            }
            lock.unlock()

            let results: [SearchMatch]
            if collectResults, let mdQuery = metadataQuery {
                mdQuery.disableUpdates()
                results = NSMetadataSpotlightBackend.mapMetadataItems(
                    from: mdQuery,
                    query: query,
                    limit: limit
                )
            } else {
                results = []
            }

            teardownOnMainActor()

            lock.lock()
            guard !resumed else {
                lock.unlock()
                return
            }
            resumed = true
            let cont = continuation
            continuation = nil
            lock.unlock()

            cont?.resume(returning: results)
        }

        @MainActor
        private func teardownOnMainActor() {
            lock.lock()
            if cleanedUpOnMain {
                lock.unlock()
                return
            }
            cleanedUpOnMain = true
            lock.unlock()

            timeoutWorkItem?.cancel()
            timeoutWorkItem = nil

            if let observer = progressObserver {
                NotificationCenter.default.removeObserver(observer)
                progressObserver = nil
            }

            if let observer = finishObserver {
                NotificationCenter.default.removeObserver(observer)
                finishObserver = nil
            }

            if let mdQuery = metadataQuery {
                mdQuery.stop()
                metadataQuery = nil
            }
        }
    }
}

// MARK: - Deterministic Test Fixture Backend

public struct StaticSpotlightBackend: SpotlightMetadataBackend {
    public struct Entry: Sendable {
        public let item: IndexedItem
        public let contentText: String
        public let kindLabel: String

        public init(item: IndexedItem, contentText: String = "", kindLabel: String = "") {
            self.item = item
            self.contentText = contentText
            self.kindLabel = kindLabel
        }
    }

    public let entries: [Entry]

    public init(entries: [Entry]) {
        self.entries = entries
    }

    public static let sampleEntries: [Entry] = [
        Entry(
            item: IndexedItem(
                id: stableNegativeID(for: "spotlight-sample:/Users/demo/Documents/Q1-Financial-Review.pdf"),
                path: "/Users/demo/Documents/Q1-Financial-Review.pdf",
                name: "Q1-Financial-Review.pdf",
                kind: .file,
                modifiedAt: 1_760_000_000,
                size: 245_760
            ),
            contentText: "Executive summary: The board reviewed and signed off on the approved operating budget for Q1 across engineering and operations.",
            kindLabel: "PDF Document"
        ),
        Entry(
            item: IndexedItem(
                id: stableNegativeID(for: "spotlight-sample:/Users/demo/Library/Mail/Schedule-Note.emlx"),
                path: "/Users/demo/Library/Mail/Schedule-Note.emlx",
                name: "Schedule-Note.emlx",
                kind: .file,
                modifiedAt: 1_759_900_000,
                size: 4_096
            ),
            contentText: "Hi team, please confirm date and time in CET before we send the final calendar invite for next week's review.",
            kindLabel: "Mail Message"
        ),
        Entry(
            item: IndexedItem(
                id: stableNegativeID(for: "spotlight-sample:/Applications/Preview.app"),
                path: "/Applications/Preview.app",
                name: "Preview.app",
                kind: .application,
                modifiedAt: 1_750_000_000,
                size: 12_582_912
            ),
            contentText: "",
            kindLabel: "Application"
        ),
        Entry(
            item: IndexedItem(
                id: stableNegativeID(for: "spotlight-sample:/Users/demo/Documents/Contracts"),
                path: "/Users/demo/Documents/Contracts",
                name: "Contracts",
                kind: .folder,
                modifiedAt: 1_755_000_000,
                size: 0
            ),
            contentText: "",
            kindLabel: "Folder"
        ),
    ]

    public func search(query: ParsedQuery, limit: Int) async -> [SearchMatch] {
        guard limit > 0, !query.trimmed.isEmpty else { return [] }

        let terms = query.lowercase.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else { return [] }

        let prepared = FuzzyMatcher.prepare(query)
        var matches: [SearchMatch] = []
        matches.reserveCapacity(min(limit, entries.count))

        for entry in entries {
            if let kindFilter = query.kindFilter, entry.item.kind != kindFilter {
                continue
            }

            let lowerContent = entry.contentText.lowercased()
            let allTermsMatch = terms.allSatisfy { term in
                entry.item.lowercaseName.contains(term)
                    || entry.item.lowercasePath.contains(term)
                    || lowerContent.contains(term)
            }
            guard allTermsMatch else { continue }

            let fuzzy = FuzzyMatcher.score(prepared: prepared, item: entry.item)
            let nameMatched = fuzzy.map { !$0.matchedRanges.isEmpty } ?? false
            let contentOnlyTerms = terms.filter { term in
                !entry.item.lowercaseName.contains(term) && lowerContent.contains(term)
            }

            let matchSource: MatchSource
            let matchedRanges: [MatchedRange]
            let snippet: String?
            let score: Double
            let lexicalScore: Double

            if nameMatched && contentOnlyTerms.isEmpty, let fuzzy {
                matchSource = entry.item.kind == .application ? .application : .filename
                matchedRanges = fuzzy.matchedRanges
                snippet = nil
                score = fuzzy.score
                lexicalScore = fuzzy.score
            } else if !contentOnlyTerms.isEmpty {
                matchSource = .fileContent
                matchedRanges = nameMatched ? (fuzzy?.matchedRanges ?? []) : []
                snippet = Self.extractSnippet(from: entry.contentText, matching: contentOnlyTerms)
                    ?? Self.fallbackSnippet(kindLabel: entry.kindLabel)
                score = fuzzy?.score ?? 180.0
                lexicalScore = fuzzy?.score ?? 0
            } else {
                matchSource = .fileContent
                matchedRanges = []
                snippet = Self.fallbackSnippet(kindLabel: entry.kindLabel)
                score = fuzzy?.score ?? 150.0
                lexicalScore = fuzzy?.score ?? 0
            }

            matches.append(
                SearchMatch(
                    id: "spotlight:\(entry.item.path)",
                    item: entry.item,
                    score: score,
                    lexicalScore: lexicalScore,
                    semanticScore: 0,
                    frecencyScore: 0,
                    matchedRanges: matchedRanges,
                    snippet: snippet,
                    matchSource: matchSource
                )
            )
        }

        matches.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.item.modifiedAt != rhs.item.modifiedAt { return lhs.item.modifiedAt > rhs.item.modifiedAt }
            let nameCmp = lhs.item.name.localizedCaseInsensitiveCompare(rhs.item.name)
            if nameCmp != .orderedSame { return nameCmp == .orderedAscending }
            return lhs.id < rhs.id
        }

        if matches.count > limit {
            return Array(matches.prefix(limit))
        }
        return matches
    }

    private static func fallbackSnippet(kindLabel: String) -> String {
        let trimmed = kindLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return "Matched in file content · \(trimmed)"
        }
        return "Matched in Spotlight metadata"
    }

    private static func extractSnippet(
        from text: String,
        matching terms: [String],
        contextRadius: Int = 48
    ) -> String? {
        let collapsed = text
            .split(whereSeparator: { $0.isWhitespace || $0.isNewline })
            .joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }

        var matchRange: Range<String.Index>?
        for term in terms where !term.isEmpty {
            if let range = collapsed.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) {
                matchRange = range
                break
            }
        }
        guard let found = matchRange else { return nil }

        let rawStart = collapsed.index(
            found.lowerBound,
            offsetBy: -contextRadius,
            limitedBy: collapsed.startIndex
        ) ?? collapsed.startIndex
        let rawEnd = collapsed.index(
            found.upperBound,
            offsetBy: contextRadius,
            limitedBy: collapsed.endIndex
        ) ?? collapsed.endIndex

        var start = rawStart
        if start > collapsed.startIndex {
            if let space = collapsed[start..<found.lowerBound].firstIndex(where: \.isWhitespace) {
                start = collapsed.index(after: space)
            }
        }

        var end = rawEnd
        if end < collapsed.endIndex {
            if let space = collapsed[found.upperBound..<end].lastIndex(where: \.isWhitespace) {
                end = space
            }
        }

        let core = String(collapsed[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !core.isEmpty else { return nil }

        let leading = start > collapsed.startIndex ? "…" : ""
        let trailing = end < collapsed.endIndex ? "…" : ""
        return "\(leading)\(core)\(trailing)"
    }
}

// MARK: - SearchSource Adapter

public final class SpotlightSearchSource: SearchSource, @unchecked Sendable {
    public let sourceID: String = "spotlight-mds"

    private let backend: any SpotlightMetadataBackend

    public init(backend: any SpotlightMetadataBackend = NSMetadataSpotlightBackend()) {
        self.backend = backend
    }

    public func search(query: ParsedQuery, limit: Int) async -> [SearchMatch] {
        guard limit > 0, !query.trimmed.isEmpty else { return [] }
        return await backend.search(query: query, limit: limit)
    }
}

// MARK: - Helpers

private func stableNegativeID(for key: String) -> Int64 {
    var hash: UInt64 = 14_695_981_039_346_656_037
    for byte in key.utf8 {
        hash ^= UInt64(byte)
        hash &*= 1_099_511_628_211
    }
    let magnitude = Int64(bitPattern: hash & 0x7FFF_FFFF_FFFF_FFFF)
    return -(magnitude == 0 ? 1 : magnitude)
}
