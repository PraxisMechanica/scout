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

public enum SpotlightBackendStatus: String, Sendable, Equatable {
    case complete
    case timedOut
    case unavailable
    case cancelled
}

public struct SpotlightSearchResponse: Sendable {
    public let matches: [SearchMatch]
    public let status: SpotlightBackendStatus

    public init(matches: [SearchMatch], status: SpotlightBackendStatus) {
        self.matches = matches
        self.status = status
    }
}

public protocol SpotlightMetadataBackend: Sendable {
    func search(query: ParsedQuery, limit: Int) async -> [SearchMatch]
    func searchWithStatus(query: ParsedQuery, limit: Int) async -> SpotlightSearchResponse
}

public extension SpotlightMetadataBackend {
    func searchWithStatus(query: ParsedQuery, limit: Int) async -> SpotlightSearchResponse {
        let matches = await search(query: query, limit: limit)
        return SpotlightSearchResponse(matches: matches, status: .complete)
    }
}

// MARK: - Production macOS NSMetadataQuery Adapter

public struct SpotlightCandidate: Sendable, Hashable {
    public let path: String
    public let displayName: String
    public let kind: ItemKind
    public let modifiedAt: TimeInterval
    public let lastUsedAt: TimeInterval
    public let size: Int64
    public let kindLabel: String
    public let contentRelevance: Double

    public init(
        path: String,
        displayName: String,
        kind: ItemKind,
        modifiedAt: TimeInterval = 0,
        lastUsedAt: TimeInterval = 0,
        size: Int64 = 0,
        kindLabel: String = "",
        contentRelevance: Double = 0
    ) {
        self.path = path
        self.displayName = displayName
        self.kind = kind
        self.modifiedAt = modifiedAt
        self.lastUsedAt = lastUsedAt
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

    private static let allowedUserLibrarySubtrees: [String] = [
        "Mail/",
        "Mobile Documents/",
        "CloudStorage/",
        "Metadata/Safari/Bookmarks/",
    ]

    private static let excludedPathSegments: [String] = [
        "/node_modules/",
        "/__pycache__/",
        "/target/debug/",
        "/target/release/",
    ]

    static let maxRawScanLimit = 10_000
    static let earlyCompletionMinElapsedSeconds: TimeInterval = 0.25

    private static let applicationContentType = "com.apple.application-bundle"
    private static let folderContentType = "public.folder"

    public init(timeoutSeconds: TimeInterval = 0.65) {
        self.timeoutSeconds = timeoutSeconds
    }

    public static func isNoisePath(_ path: String, homeDirectory: String = NSHomeDirectory()) -> Bool {
        guard !path.isEmpty else { return true }

        // Anchor Library exclusions to actual user and system Library roots so ordinary
        // project directories like `~/Code/Library/privacy.md` are preserved.
        let normalizedHome = homeDirectory.hasSuffix("/")
            ? String(homeDirectory.dropLast())
            : homeDirectory
        let userLibraryRoot = "\(normalizedHome)/Library/"
        if !normalizedHome.isEmpty && path.hasPrefix(userLibraryRoot) {
            let remainder = path.dropFirst(userLibraryRoot.count)
            let isAllowed = allowedUserLibrarySubtrees.contains { remainder.hasPrefix($0) }
            if !isAllowed {
                return true
            }
        } else if path.hasPrefix("/Library/") || path.hasPrefix("/System/Library/") {
            return true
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
        limit: Int,
        homeDirectory: String = NSHomeDirectory(),
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> [SearchMatch] {
        guard limit > 0, !candidates.isEmpty else { return [] }

        let prepared = FuzzyMatcher.prepare(query)
        let terms = query.lowercase.split(whereSeparator: \.isWhitespace).map(String.init)
        let isMultiWord = terms.count > 1
        var matches: [SearchMatch] = []
        matches.reserveCapacity(min(candidates.count, max(limit * 4, 64)))
        var seenPaths: Set<String> = []

        for candidate in candidates {
            let path = candidate.path
            guard !path.isEmpty, !isNoisePath(path, homeDirectory: homeDirectory) else { continue }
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

            // MDQuery.h:955-979 omits content relevance for multiple kMDItemTextContent predicates.
            // Fall back deterministically to multi-term filename/path coverage + recency decay.
            let fallbackBoost: Double
            if isMultiWord && relevance == 0 {
                let lowerName = displayName.lowercased()
                let lowerParent = (path as NSString).deletingLastPathComponent.lowercased()
                var filenameHits = 0
                var pathHits = 0
                for term in terms {
                    if lowerName.contains(term) {
                        filenameHits += 1
                    } else if lowerParent.contains(term) {
                        pathHits += 1
                    }
                }
                let termCount = Double(terms.count)
                let coverageBoost = (Double(filenameHits) / termCount) * 30.0
                    + (Double(pathHits) / termCount) * 12.0

                let effectiveDate = max(candidate.lastUsedAt, candidate.modifiedAt)
                let recencyBoost: Double
                if effectiveDate > 0 {
                    let ageDays = max(0, (now - effectiveDate) / 86_400.0)
                    recencyBoost = (1.0 / (1.0 + ageDays / 30.0)) * 20.0
                } else {
                    recencyBoost = 0
                }
                fallbackBoost = coverageBoost + recencyBoost
            } else {
                fallbackBoost = 0
            }

            let matchSource: MatchSource
            let matchedRanges: [MatchedRange]
            let snippet: String?
            let score: Double
            let lexicalScore: Double

            if matchedInName, let fuzzy {
                matchSource = candidate.kind == .application ? .application : .filename
                matchedRanges = fuzzy.matchedRanges
                snippet = nil
                score = fuzzy.score
                    + (candidate.kind == .application ? 180.0 : 40.0)
                    + relevance * 60.0
                    + fallbackBoost
                lexicalScore = fuzzy.score
            } else {
                matchSource = .fileContent
                matchedRanges = []
                snippet = contentKindDescription(kindLabel: kindLabel)
                score = min(fuzzy?.score ?? 0, 260.0)
                    + 120.0
                    + relevance * 120.0
                    + fallbackBoost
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

        sortMatches(&matches)

        if matches.count > limit {
            return Array(matches.prefix(limit))
        }
        return matches
    }

    public static func buildFilenamePredicate(for query: ParsedQuery) -> NSPredicate? {
        buildPredicate(for: query, includeContent: false)
    }

    public static func buildPredicate(for query: ParsedQuery) -> NSPredicate? {
        buildPredicate(for: query, includeContent: true)
    }

    private static func buildPredicate(for query: ParsedQuery, includeContent: Bool) -> NSPredicate? {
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
            if includeContent {
                let contentPredicate = NSPredicate(format: "%K LIKE[cd] %@", textContentKey, pattern)
                subpredicates.append(
                    NSCompoundPredicate(orPredicateWithSubpredicates: [namePredicate, contentPredicate])
                )
            } else {
                subpredicates.append(namePredicate)
            }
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
        await searchWithStatus(query: query, limit: limit).matches
    }

    public func searchWithStatus(query: ParsedQuery, limit: Int) async -> SpotlightSearchResponse {
        guard !Task.isCancelled else {
            return SpotlightSearchResponse(matches: [], status: .cancelled)
        }
        guard limit > 0,
              let filenamePredicate = Self.buildFilenamePredicate(for: query),
              let contentPredicate = Self.buildPredicate(for: query)
        else {
            return SpotlightSearchResponse(matches: [], status: .complete)
        }

        async let filenameResponse = runQuery(
            query: query,
            predicate: filenamePredicate,
            limit: limit
        )
        async let contentResponse = runQuery(
            query: query,
            predicate: contentPredicate,
            limit: limit
        )

        let fnResp = await filenameResponse
        let ctResp = await contentResponse

        let mergedMatches = Self.mergeMatches(
            primary: fnResp.matches,
            secondary: ctResp.matches,
            limit: limit
        )
        let mergedStatus = Self.mergeStatuses(
            fnResp.status,
            ctResp.status,
            hasMatches: !mergedMatches.isEmpty,
            taskCancelled: Task.isCancelled
        )

        return SpotlightSearchResponse(matches: mergedMatches, status: mergedStatus)
    }

    private func runQuery(
        query: ParsedQuery,
        predicate: NSPredicate,
        limit: Int
    ) async -> SpotlightSearchResponse {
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

    static func mergeMatches(
        primary: [SearchMatch],
        secondary: [SearchMatch],
        limit: Int
    ) -> [SearchMatch] {
        guard limit > 0 else { return [] }
        if secondary.isEmpty {
            return primary.count > limit ? Array(primary.prefix(limit)) : primary
        }
        if primary.isEmpty {
            return secondary.count > limit ? Array(secondary.prefix(limit)) : secondary
        }

        var byID: [String: SearchMatch] = [:]
        byID.reserveCapacity(primary.count + secondary.count)

        for match in primary {
            byID[match.id] = match
        }
        for match in secondary {
            guard let existing = byID[match.id] else {
                byID[match.id] = match
                continue
            }
            let existingIsName = existing.matchSource != .fileContent
            let incomingIsName = match.matchSource != .fileContent
            if incomingIsName && !existingIsName {
                byID[match.id] = match
            } else if incomingIsName == existingIsName && match.score > existing.score {
                byID[match.id] = match
            }
        }

        var merged = Array(byID.values)
        sortMatches(&merged)
        if merged.count > limit {
            return Array(merged.prefix(limit))
        }
        return merged
    }

    static func mergeStatuses(
        _ lhs: SpotlightBackendStatus,
        _ rhs: SpotlightBackendStatus,
        hasMatches: Bool,
        taskCancelled: Bool
    ) -> SpotlightBackendStatus {
        if taskCancelled {
            return .cancelled
        }
        if !hasMatches && (lhs == .timedOut || rhs == .timedOut) {
            return .timedOut
        }
        if lhs == .complete || rhs == .complete {
            return .complete
        }
        if lhs == .cancelled || rhs == .cancelled {
            return .cancelled
        }
        if lhs == .timedOut || rhs == .timedOut {
            return .timedOut
        }
        return .unavailable
    }

    private static func sortMatches(_ matches: inout [SearchMatch]) {
        matches.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.lexicalScore != rhs.lexicalScore { return lhs.lexicalScore > rhs.lexicalScore }
            if lhs.item.modifiedAt != rhs.item.modifiedAt { return lhs.item.modifiedAt > rhs.item.modifiedAt }
            let nameCmp = lhs.item.name.localizedCaseInsensitiveCompare(rhs.item.name)
            if nameCmp != .orderedSame { return nameCmp == .orderedAscending }
            return lhs.id < rhs.id
        }
    }

    static func mapMetadataItems(
        from metadataQuery: NSMetadataQuery,
        query: ParsedQuery,
        limit: Int,
        homeDirectory: String = NSHomeDirectory(),
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> [SearchMatch] {
        let count = metadataQuery.resultCount
        guard count > 0, limit > 0 else { return [] }

        let maxAccepted = max(limit * 12, 300)
        let maxRawScan = min(count, maxRawScanLimit)

        let pathKey = kMDItemPath as String
        let displayNameKey = kMDItemDisplayName as String
        let contentTypeTreeKey = kMDItemContentTypeTree as String
        let modifiedDateKey = kMDItemFSContentChangeDate as String
        let lastUsedDateKey = kMDItemLastUsedDate as String
        let sizeKey = kMDItemFSSize as String
        let kindKey = kMDItemKind as String
        let relevanceKey = NSMetadataQueryResultContentRelevanceAttribute

        var candidates: [SpotlightCandidate] = []
        candidates.reserveCapacity(min(maxAccepted, max(limit * 4, 64)))
        var seenPaths: Set<String> = []

        for index in 0..<maxRawScan {
            if candidates.count >= maxAccepted {
                break
            }
            guard let mdItem = metadataQuery.result(at: index) as? NSMetadataItem else {
                continue
            }
            guard let path = mdItem.value(forAttribute: pathKey) as? String,
                  !path.isEmpty,
                  !isNoisePath(path, homeDirectory: homeDirectory)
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
            let lastUsedDate = mdItem.value(forAttribute: lastUsedDateKey) as? Date
            let lastUsedAt = lastUsedDate?.timeIntervalSince1970 ?? 0
            let size = (mdItem.value(forAttribute: sizeKey) as? NSNumber)?.int64Value ?? 0
            let kindLabel = (mdItem.value(forAttribute: kindKey) as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let queryRelevance = (metadataQuery.value(ofAttribute: relevanceKey, forResultAt: index) as? NSNumber)?.doubleValue
            let itemRelevance = (mdItem.value(forAttribute: relevanceKey) as? NSNumber)?.doubleValue
            let relevance = queryRelevance ?? itemRelevance ?? 0

            candidates.append(
                SpotlightCandidate(
                    path: path,
                    displayName: displayName,
                    kind: kind,
                    modifiedAt: modifiedAt,
                    lastUsedAt: lastUsedAt,
                    size: size,
                    kindLabel: kindLabel,
                    contentRelevance: relevance
                )
            )
        }

        return rankSpotlightCandidates(
            candidates,
            query: query,
            limit: limit,
            homeDirectory: homeDirectory,
            now: now
        )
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

    final class QuerySession: @unchecked Sendable {
        private enum State {
            case pending
            case attached(CheckedContinuation<SpotlightSearchResponse, Never>)
            case cancelledBeforeAttach
            case finished
        }

        private let query: ParsedQuery
        private let predicate: NSPredicate
        private let limit: Int
        private let timeoutSeconds: TimeInterval
        private let homeDirectory: String
        private let queryFactory: @MainActor @Sendable () -> NSMetadataQuery

        private let lock = NSLock()
        private var state: State = .pending
        private var startedOnMain = false
        private var cleanedUpOnMain = false

        // Accessed exclusively on the main actor.
        private var metadataQuery: NSMetadataQuery?
        private var finishObserver: NSObjectProtocol?
        private var progressObserver: NSObjectProtocol?
        private var startTime: CFAbsoluteTime = 0
        private var timeoutWorkItem: DispatchWorkItem?
        private var lastInspectedIndex = 0
        private var acceptedNonNoiseCount = 0
        private var seenProgressPaths: Set<String> = []

        init(
            query: ParsedQuery,
            predicate: NSPredicate,
            limit: Int,
            timeoutSeconds: TimeInterval,
            homeDirectory: String = NSHomeDirectory(),
            queryFactory: @escaping @MainActor @Sendable () -> NSMetadataQuery = { NSMetadataQuery() }
        ) {
            self.query = query
            self.predicate = predicate
            self.limit = limit
            self.timeoutSeconds = max(0, timeoutSeconds)
            self.homeDirectory = homeDirectory
            self.queryFactory = queryFactory
        }

        func attach(continuation: CheckedContinuation<SpotlightSearchResponse, Never>) -> Bool {
            lock.lock()
            switch state {
            case .pending:
                state = .attached(continuation)
                lock.unlock()
                return true
            case .cancelledBeforeAttach, .finished, .attached:
                lock.unlock()
                continuation.resume(returning: SpotlightSearchResponse(matches: [], status: .cancelled))
                return false
            }
        }

        @MainActor
        func startOnMainActor() {
            lock.lock()
            switch state {
            case .pending, .attached:
                if startedOnMain {
                    lock.unlock()
                    return
                }
                startedOnMain = true
                lock.unlock()
            case .cancelledBeforeAttach, .finished:
                lock.unlock()
                return
            }

            let mdQuery = queryFactory()
            mdQuery.predicate = predicate
            mdQuery.searchScopes = NSMetadataSpotlightBackend.defaultSearchScopes
            mdQuery.sortDescriptors = [
                NSSortDescriptor(key: NSMetadataQueryResultContentRelevanceAttribute, ascending: false),
                NSSortDescriptor(key: kMDItemLastUsedDate as String, ascending: false),
            ]

            metadataQuery = mdQuery
            startTime = CFAbsoluteTimeGetCurrent()
            lastInspectedIndex = 0
            acceptedNonNoiseCount = 0
            seenProgressPaths.removeAll(keepingCapacity: true)

            let earlyAcceptedThreshold = max(limit * 4, 100)
            let progressObs = NotificationCenter.default.addObserver(
                forName: .NSMetadataQueryGatheringProgress,
                object: mdQuery,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.handleGatheringProgressOnMainActor(earlyAcceptedThreshold: earlyAcceptedThreshold)
                }
            }
            progressObserver = progressObs

            let observer = NotificationCenter.default.addObserver(
                forName: .NSMetadataQueryDidFinishGathering,
                object: mdQuery,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.completeOnMainActor(status: .complete, collectResults: true)
                }
            }
            finishObserver = observer

            let workItem = DispatchWorkItem { [weak self] in
                Task { @MainActor in
                    self?.completeOnMainActor(status: .timedOut, collectResults: true)
                }
            }
            timeoutWorkItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + timeoutSeconds, execute: workItem)

            lock.lock()
            let stillActive: Bool
            switch state {
            case .pending, .attached:
                stillActive = true
            case .cancelledBeforeAttach, .finished:
                stillActive = false
            }
            lock.unlock()

            guard stillActive else {
                teardownOnMainActor()
                return
            }

            if !mdQuery.start() {
                completeOnMainActor(status: .unavailable, collectResults: false)
            }
        }

        @MainActor
        func handleGatheringProgressOnMainActor(
            earlyAcceptedThreshold: Int,
            now: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()
        ) {
            guard let activeQuery = metadataQuery else { return }
            activeQuery.disableUpdates()
            let count = activeQuery.resultCount
            if count < lastInspectedIndex {
                lastInspectedIndex = count
            }
            let upperBound = min(count, NSMetadataSpotlightBackend.maxRawScanLimit)
            let pathKey = kMDItemPath as String

            if lastInspectedIndex < upperBound {
                for index in lastInspectedIndex..<upperBound {
                    guard let mdItem = activeQuery.result(at: index) as? NSMetadataItem,
                          let path = mdItem.value(forAttribute: pathKey) as? String,
                          !path.isEmpty,
                          !NSMetadataSpotlightBackend.isNoisePath(path, homeDirectory: homeDirectory)
                    else {
                        continue
                    }
                    if seenProgressPaths.insert(path).inserted {
                        acceptedNonNoiseCount += 1
                    }
                }
                lastInspectedIndex = upperBound
            }

            let elapsed = now - startTime
            if acceptedNonNoiseCount >= earlyAcceptedThreshold
                && elapsed >= NSMetadataSpotlightBackend.earlyCompletionMinElapsedSeconds
            {
                completeOnMainActor(status: .complete, collectResults: true)
            } else {
                activeQuery.enableUpdates()
            }
        }

        func cancel() {
            lock.lock()
            let cont: CheckedContinuation<SpotlightSearchResponse, Never>?
            switch state {
            case .pending:
                state = .cancelledBeforeAttach
                cont = nil
            case let .attached(existing):
                state = .finished
                cont = existing
            case .cancelledBeforeAttach, .finished:
                cont = nil
            }
            let needsMainCleanup = startedOnMain && !cleanedUpOnMain
            lock.unlock()

            if needsMainCleanup {
                Task { @MainActor in
                    self.teardownOnMainActor()
                }
            }

            cont?.resume(returning: SpotlightSearchResponse(matches: [], status: .cancelled))
        }

        @MainActor
        func completeOnMainActor(status: SpotlightBackendStatus, collectResults: Bool) {
            lock.lock()
            let isAttached: Bool
            if case .attached = state {
                isAttached = true
            } else {
                isAttached = false
            }
            lock.unlock()

            guard isAttached else {
                teardownOnMainActor()
                return
            }

            let results: [SearchMatch]
            if collectResults, let mdQuery = metadataQuery {
                mdQuery.disableUpdates()
                results = NSMetadataSpotlightBackend.mapMetadataItems(
                    from: mdQuery,
                    query: query,
                    limit: limit,
                    homeDirectory: homeDirectory
                )
            } else {
                results = []
            }

            teardownOnMainActor()

            lock.lock()
            guard case let .attached(cont) = state else {
                lock.unlock()
                return
            }
            state = .finished
            lock.unlock()

            cont.resume(returning: SpotlightSearchResponse(matches: results, status: status))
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
        await searchWithStatus(query: query, limit: limit).matches
    }

    public func searchWithStatus(query: ParsedQuery, limit: Int) async -> SpotlightSearchResponse {
        guard limit > 0, !query.trimmed.isEmpty else {
            return SpotlightSearchResponse(matches: [], status: .complete)
        }
        return await backend.searchWithStatus(query: query, limit: limit)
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
