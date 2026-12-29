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
    case partialLimit
    case partialTimeout
    case partialUnavailable
    case timedOut
    case unavailable
    case cancelled
    case skipped
}

public struct SpotlightSearchResponse: Sendable {
    public let matches: [SearchMatch]
    public let status: SpotlightBackendStatus

    public init(matches: [SearchMatch], status: SpotlightBackendStatus) {
        self.matches = matches
        self.status = status
    }
}

public enum SpotlightFooterFormatter {
    public static func rightText(
        matches: [SearchMatch],
        elapsedMilliseconds: Double,
        status: SpotlightBackendStatus,
        isSearching: Bool,
        hasQuery: Bool
    ) -> String {
        if isSearching {
            let fallback = status == .skipped ? "settings" : "mds"
            if !matches.isEmpty && hasQuery {
                let formattedMs = String(format: "%.1f ms", elapsedMilliseconds)
                let count = matches.count
                let hitLabel = count == 1 ? "1 hit" : "\(count) hits"
                let source = sourceLabel(for: matches, fallback: fallback)
                return "\(hitLabel) · \(formattedMs) · \(source) · searching…"
            }
            return status == .skipped ? "Searching · settings" : "Searching · mds"
        }

        guard hasQuery else {
            return "mds"
        }

        let formattedMs = String(format: "%.1f ms", elapsedMilliseconds)
        let count = matches.count
        let hitLabel = count == 1 ? "1 hit" : "\(count) hits"
        let hasMetadataMatches = matches.contains { $0.matchSource != .systemSetting }
        let hasSettingsMatches = matches.contains { $0.matchSource == .systemSetting }
        let source = sourceLabel(for: matches, fallback: status == .skipped ? "settings" : "mds")

        switch status {
        case .skipped:
            return "\(hitLabel) · \(formattedMs) · settings"
        case .unavailable:
            if count == 0 {
                return "\(formattedMs) · Spotlight metadata unavailable"
            }
            if hasSettingsMatches && !hasMetadataMatches {
                return "\(hitLabel) · \(formattedMs) · settings · Spotlight unavailable"
            }
            return "\(hitLabel) · \(formattedMs) · \(source) · Spotlight unavailable"
        case .partialUnavailable:
            if count == 0 {
                return "\(formattedMs) · Spotlight partial (unavailable)"
            }
            return "\(hitLabel) · \(formattedMs) · \(source) · Spotlight partial (unavailable)"
        case .timedOut:
            if count == 0 {
                return "\(formattedMs) · Spotlight timed out"
            }
            return "\(hitLabel) · \(formattedMs) · \(source) · Spotlight timed out"
        case .partialTimeout:
            if count == 0 {
                return "\(formattedMs) · partial · timed out"
            }
            return "\(hitLabel) · \(formattedMs) · \(source) · partial · timed out"
        case .partialLimit:
            if count == 0 {
                return "\(formattedMs) · Spotlight partial (limit)"
            }
            return "\(hitLabel) · \(formattedMs) · \(source) · partial"
        case .complete, .cancelled:
            return "\(hitLabel) · \(formattedMs) · \(source)"
        }
    }

    private static func sourceLabel(for matches: [SearchMatch], fallback: String) -> String {
        let hasMetadataMatches = matches.contains { $0.matchSource != .systemSetting }
        let hasSettingsMatches = matches.contains { $0.matchSource == .systemSetting }
        switch (hasMetadataMatches, hasSettingsMatches) {
        case (true, true):
            return "mds · settings"
        case (true, false):
            return "mds"
        case (false, true):
            return "settings"
        case (false, false):
            return fallback
        }
    }
}

public protocol SpotlightMetadataBackend: Sendable {
    func search(query: ParsedQuery, limit: Int) async -> [SearchMatch]
    func searchWithStatus(query: ParsedQuery, limit: Int) async -> SpotlightSearchResponse
    func searchStreaming(
        query: ParsedQuery,
        limit: Int,
        onPartial: @Sendable (SpotlightSearchResponse) -> Void
    ) async -> SpotlightSearchResponse
}

public extension SpotlightMetadataBackend {
    func searchWithStatus(query: ParsedQuery, limit: Int) async -> SpotlightSearchResponse {
        let matches = await search(query: query, limit: limit)
        return SpotlightSearchResponse(matches: matches, status: .complete)
    }

    func searchStreaming(
        query: ParsedQuery,
        limit: Int,
        onPartial: @Sendable (SpotlightSearchResponse) -> Void
    ) async -> SpotlightSearchResponse {
        await searchWithStatus(query: query, limit: limit)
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
    public let isFromFilenameQuery: Bool

    public init(
        path: String,
        displayName: String,
        kind: ItemKind,
        modifiedAt: TimeInterval = 0,
        lastUsedAt: TimeInterval = 0,
        size: Int64 = 0,
        kindLabel: String = "",
        contentRelevance: Double = 0,
        isFromFilenameQuery: Bool = false
    ) {
        self.path = path
        self.displayName = displayName
        self.kind = kind
        self.modifiedAt = modifiedAt
        self.lastUsedAt = lastUsedAt
        self.size = size
        self.kindLabel = kindLabel
        self.contentRelevance = contentRelevance
        self.isFromFilenameQuery = isFromFilenameQuery
    }
}

public final class NSMetadataSpotlightBackend: SpotlightMetadataBackend, @unchecked Sendable {
    typealias QueryRunner = @Sendable (
        _ query: ParsedQuery,
        _ predicate: NSPredicate,
        _ limit: Int,
        _ isFromFilenameQuery: Bool
    ) async -> SpotlightSearchResponse

    struct ExtractedCandidates: Sendable {
        let candidates: [SpotlightCandidate]
        let hitRawLimit: Bool
        let cancelled: Bool
    }

    public let timeoutSeconds: TimeInterval
    private let customQueryRunner: QueryRunner?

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

    static let maxRawScanLimit = 25_000
    static let mainActorScanChunkSize = 250
    static let earlyCompletionMinElapsedSeconds: TimeInterval = 0.25
    static let progressThrottleSeconds: TimeInterval = 0.10

    private static let applicationContentType = "com.apple.application-bundle"
    private static let folderContentType = "public.folder"

    public init(timeoutSeconds: TimeInterval = 0.65) {
        self.timeoutSeconds = timeoutSeconds
        self.customQueryRunner = nil
    }

    init(timeoutSeconds: TimeInterval = 0.65, queryRunner: @escaping QueryRunner) {
        self.timeoutSeconds = timeoutSeconds
        self.customQueryRunner = queryRunner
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
        let foldedQueryText = query.trimmed.folding(
            options: [.caseInsensitive, .diacriticInsensitive],
            locale: .current
        )
        let foldedPrepared: FuzzyMatcher.PreparedQuery? = foldedQueryText.isEmpty
            ? nil
            : FuzzyMatcher.prepare(
                ParsedQuery(
                    raw: foldedQueryText,
                    trimmed: foldedQueryText,
                    lowercase: foldedQueryText,
                    tokens: foldedQueryText.split(whereSeparator: \.isWhitespace).map(String.init),
                    trigrams: [],
                    charMask: PathTokenizer.charMask(for: foldedQueryText),
                    kindFilter: query.kindFilter
                )
            )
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
            let matchedInNameViaFuzzy = fuzzy.map { !$0.matchedRanges.isEmpty } ?? false
            let matchedInNameViaDiacritics = foldedTermsMatchName(terms: terms, displayName: displayName)
            let treatAsFilenameMatch = matchedInNameViaFuzzy
                || matchedInNameViaDiacritics
                || candidate.isFromFilenameQuery

            // MDQuery.h:955-979 omits content relevance for multiple kMDItemTextContent predicates.
            // Fall back deterministically to multi-term filename/path coverage + recency decay.
            let fallbackBoost: Double
            if isMultiWord && relevance == 0 {
                let foldedName = displayName.folding(
                    options: [.caseInsensitive, .diacriticInsensitive],
                    locale: .current
                )
                let foldedParent = (path as NSString).deletingLastPathComponent.folding(
                    options: [.caseInsensitive, .diacriticInsensitive],
                    locale: .current
                )
                var filenameHits = 0
                var pathHits = 0
                for term in terms {
                    let foldedTerm = term.folding(
                        options: [.caseInsensitive, .diacriticInsensitive],
                        locale: .current
                    )
                    guard !foldedTerm.isEmpty else { continue }
                    if foldedName.contains(foldedTerm) {
                        filenameHits += 1
                    } else if foldedParent.contains(foldedTerm) {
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

            if treatAsFilenameMatch {
                let baseLexical: Double
                if let fuzzy, matchedInNameViaFuzzy, fuzzy.isExactOrPrefix {
                    baseLexical = fuzzy.score
                    matchedRanges = fuzzy.matchedRanges
                } else if matchedInNameViaDiacritics {
                    let queryOrNameHasDiacritics = containsDiacritics(displayName)
                        || containsDiacritics(query.trimmed)
                    let foldedScore = diacriticFilenameScore(
                        displayName: displayName,
                        path: path,
                        kind: candidate.kind,
                        modifiedAt: candidate.modifiedAt,
                        size: candidate.size,
                        foldedPrepared: foldedPrepared,
                        requiresFoldingPenalty: queryOrNameHasDiacritics
                    )
                    if let foldedScore {
                        if let fuzzy, matchedInNameViaFuzzy, !queryOrNameHasDiacritics, fuzzy.score >= foldedScore {
                            baseLexical = fuzzy.score
                            matchedRanges = fuzzy.matchedRanges
                        } else if let fuzzy, matchedInNameViaFuzzy, fuzzy.score > foldedScore {
                            baseLexical = fuzzy.score
                            matchedRanges = fuzzy.matchedRanges
                        } else {
                            baseLexical = foldedScore
                            matchedRanges = diacriticMatchedRanges(in: displayName, terms: terms)
                        }
                    } else if let fuzzy, matchedInNameViaFuzzy {
                        baseLexical = fuzzy.score
                        matchedRanges = fuzzy.matchedRanges
                    } else {
                        baseLexical = max(fuzzy?.score ?? 0, 320.0)
                        matchedRanges = fuzzy?.matchedRanges ?? diacriticMatchedRanges(in: displayName, terms: terms)
                    }
                } else if let fuzzy, matchedInNameViaFuzzy {
                    baseLexical = fuzzy.score
                    matchedRanges = fuzzy.matchedRanges
                } else {
                    baseLexical = max(fuzzy?.score ?? 0, 320.0)
                    matchedRanges = fuzzy?.matchedRanges ?? []
                }
                matchSource = candidate.kind == .application ? .application : .filename
                snippet = nil
                score = baseLexical
                    + (candidate.kind == .application ? 180.0 : 40.0)
                    + relevance * 60.0
                    + fallbackBoost
                lexicalScore = baseLexical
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

    private enum SplitQueryKind: Sendable {
        case filename
        case content
    }

    public func search(query: ParsedQuery, limit: Int) async -> [SearchMatch] {
        await searchWithStatus(query: query, limit: limit).matches
    }

    public func searchWithStatus(query: ParsedQuery, limit: Int) async -> SpotlightSearchResponse {
        await searchStreaming(query: query, limit: limit, onPartial: { _ in })
    }

    public func searchStreaming(
        query: ParsedQuery,
        limit: Int,
        onPartial: @Sendable (SpotlightSearchResponse) -> Void
    ) async -> SpotlightSearchResponse {
        guard !Task.isCancelled else {
            return SpotlightSearchResponse(matches: [], status: .cancelled)
        }
        if query.kindFilter == .systemSetting {
            return SpotlightSearchResponse(matches: [], status: .skipped)
        }
        guard limit > 0,
              Self.buildFilenamePredicate(for: query) != nil,
              Self.buildPredicate(for: query) != nil
        else {
            return SpotlightSearchResponse(matches: [], status: .complete)
        }

        let runner: QueryRunner = customQueryRunner ?? { [timeoutSeconds] query, predicate, limit, isFromFilenameQuery in
            await Self.executeQuerySession(
                query: query,
                predicate: predicate,
                limit: limit,
                isFromFilenameQuery: isFromFilenameQuery,
                timeoutSeconds: timeoutSeconds
            )
        }

        var fnResp: SpotlightSearchResponse?
        var ctResp: SpotlightSearchResponse?

        await withTaskGroup(of: (SplitQueryKind, SpotlightSearchResponse).self) { group in
            group.addTask {
                guard let predicate = Self.buildFilenamePredicate(for: query) else {
                    return (.filename, SpotlightSearchResponse(matches: [], status: .complete))
                }
                let response = await runner(query, predicate, limit, true)
                return (.filename, response)
            }
            group.addTask {
                guard let predicate = Self.buildPredicate(for: query) else {
                    return (.content, SpotlightSearchResponse(matches: [], status: .complete))
                }
                let response = await runner(query, predicate, limit, false)
                return (.content, response)
            }

            for await (kind, response) in group {
                switch kind {
                case .filename:
                    fnResp = response
                    if ctResp == nil && !Task.isCancelled && response.status != .cancelled {
                        onPartial(response)
                    }
                case .content:
                    ctResp = response
                }
            }
        }

        let resolvedFilename = fnResp ?? SpotlightSearchResponse(matches: [], status: .cancelled)
        let resolvedContent = ctResp ?? SpotlightSearchResponse(matches: [], status: .cancelled)

        let mergedStatus = Self.combineStatuses(
            filename: resolvedFilename.status,
            content: resolvedContent.status,
            taskCancelled: Task.isCancelled
        )

        if mergedStatus == .cancelled {
            return SpotlightSearchResponse(matches: [], status: .cancelled)
        }

        let mergedMatches = Self.mergeMatches(
            primary: resolvedFilename.matches,
            secondary: resolvedContent.matches,
            limit: limit
        )

        return SpotlightSearchResponse(matches: mergedMatches, status: mergedStatus)
    }

    private static func executeQuerySession(
        query: ParsedQuery,
        predicate: NSPredicate,
        limit: Int,
        isFromFilenameQuery: Bool,
        timeoutSeconds: TimeInterval
    ) async -> SpotlightSearchResponse {
        let session = QuerySession(
            query: query,
            predicate: predicate,
            limit: limit,
            isFromFilenameQuery: isFromFilenameQuery,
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

    static func combineStatuses(
        filename lhs: SpotlightBackendStatus,
        content rhs: SpotlightBackendStatus,
        taskCancelled: Bool
    ) -> SpotlightBackendStatus {
        if taskCancelled || lhs == .cancelled || rhs == .cancelled {
            return .cancelled
        }
        if lhs == .skipped && rhs == .skipped {
            return .skipped
        }
        if lhs == .skipped { return rhs }
        if rhs == .skipped { return lhs }

        if lhs == .unavailable && rhs == .unavailable {
            return .unavailable
        }
        if lhs == .unavailable || rhs == .unavailable {
            return .partialUnavailable
        }
        if lhs == .timedOut && rhs == .timedOut {
            return .timedOut
        }
        if lhs == .timedOut || rhs == .timedOut {
            return .partialTimeout
        }
        if lhs == .partialUnavailable || rhs == .partialUnavailable {
            return .partialUnavailable
        }
        if lhs == .partialTimeout || rhs == .partialTimeout {
            return .partialTimeout
        }
        if lhs == .partialLimit || rhs == .partialLimit {
            return .partialLimit
        }
        return .complete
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

    private static func containsDiacritics(_ text: String) -> Bool {
        text.folding(options: .diacriticInsensitive, locale: .current) != text
    }

    private static func foldedTermsMatchName(terms: [String], displayName: String) -> Bool {
        guard !terms.isEmpty else { return false }
        let foldedName = displayName.folding(
            options: [.caseInsensitive, .diacriticInsensitive],
            locale: .current
        )
        return terms.allSatisfy { term in
            let foldedTerm = term.folding(
                options: [.caseInsensitive, .diacriticInsensitive],
                locale: .current
            )
            return !foldedTerm.isEmpty && foldedName.contains(foldedTerm)
        }
    }

    private static let diacriticFoldPenalty: Double = 5.0

    private static func diacriticFilenameScore(
        displayName: String,
        path: String,
        kind: ItemKind,
        modifiedAt: TimeInterval,
        size: Int64,
        foldedPrepared: FuzzyMatcher.PreparedQuery?,
        requiresFoldingPenalty: Bool
    ) -> Double? {
        guard let foldedPrepared else { return nil }
        let foldedName = displayName.folding(
            options: [.caseInsensitive, .diacriticInsensitive],
            locale: .current
        )
        let foldedPath = path.folding(
            options: [.caseInsensitive, .diacriticInsensitive],
            locale: .current
        )
        let foldedItem = IndexedItem(
            id: 0,
            path: foldedPath,
            name: foldedName,
            kind: kind,
            modifiedAt: modifiedAt,
            size: size
        )
        guard let result = FuzzyMatcher.score(prepared: foldedPrepared, item: foldedItem),
              !result.matchedRanges.isEmpty
        else {
            return nil
        }
        let penalty = requiresFoldingPenalty ? diacriticFoldPenalty : 0.0
        return max(result.score - penalty, 320.0)
    }

    private static func diacriticMatchedRanges(in displayName: String, terms: [String]) -> [MatchedRange] {
        guard !displayName.isEmpty, !terms.isEmpty else { return [] }
        var rawRanges: [MatchedRange] = []
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        for term in terms where !term.isEmpty {
            if let range = displayName.range(of: term, options: options) {
                let lower = displayName.distance(from: displayName.startIndex, to: range.lowerBound)
                let upper = displayName.distance(from: displayName.startIndex, to: range.upperBound)
                if lower < upper {
                    rawRanges.append(MatchedRange(lowerBound: lower, upperBound: upper))
                }
            }
        }
        guard !rawRanges.isEmpty else { return [] }
        rawRanges.sort { lhs, rhs in
            if lhs.lowerBound != rhs.lowerBound { return lhs.lowerBound < rhs.lowerBound }
            return lhs.upperBound < rhs.upperBound
        }
        var coalesced: [MatchedRange] = [rawRanges[0]]
        for next in rawRanges.dropFirst() {
            let last = coalesced[coalesced.count - 1]
            if next.lowerBound <= last.upperBound {
                coalesced[coalesced.count - 1] = MatchedRange(
                    lowerBound: last.lowerBound,
                    upperBound: max(last.upperBound, next.upperBound)
                )
            } else {
                coalesced.append(next)
            }
        }
        return coalesced
    }

    struct CandidateChunkResult {
        let nextIndex: Int
        let maxRawScan: Int
        let totalCount: Int
        let hitRawLimit: Bool
        let isComplete: Bool
        let cancelled: Bool
    }

    static func extractCandidatesChunk(
        from metadataQuery: NSMetadataQuery,
        startIndex: Int,
        chunkSize: Int,
        maxAccepted: Int,
        isFromFilenameQuery: Bool,
        homeDirectory: String,
        candidates: inout [SpotlightCandidate],
        seenPaths: inout Set<String>,
        isCancelled: () -> Bool = { false }
    ) -> CandidateChunkResult {
        let count = metadataQuery.resultCount
        let maxRawScan = min(count, maxRawScanLimit)
        guard count > 0, startIndex < maxRawScan, candidates.count < maxAccepted else {
            let hitRawLimit = (maxRawScan < count) && (candidates.count < maxAccepted)
            return CandidateChunkResult(
                nextIndex: min(startIndex, maxRawScan),
                maxRawScan: maxRawScan,
                totalCount: count,
                hitRawLimit: hitRawLimit,
                isComplete: true,
                cancelled: false
            )
        }

        let chunkEnd = min(maxRawScan, startIndex + max(1, chunkSize))
        let pathKey = kMDItemPath as String
        let displayNameKey = kMDItemDisplayName as String
        let contentTypeTreeKey = kMDItemContentTypeTree as String
        let modifiedDateKey = kMDItemFSContentChangeDate as String
        let lastUsedDateKey = kMDItemLastUsedDate as String
        let sizeKey = kMDItemFSSize as String
        let kindKey = kMDItemKind as String
        let relevanceKey = NSMetadataQueryResultContentRelevanceAttribute

        var nextIndex = startIndex
        for index in startIndex..<chunkEnd {
            if isCancelled() {
                return CandidateChunkResult(
                    nextIndex: index,
                    maxRawScan: maxRawScan,
                    totalCount: count,
                    hitRawLimit: false,
                    isComplete: false,
                    cancelled: true
                )
            }
            if candidates.count >= maxAccepted {
                nextIndex = index
                break
            }
            nextIndex = index + 1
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
                    contentRelevance: relevance,
                    isFromFilenameQuery: isFromFilenameQuery
                )
            )
        }

        let isComplete = (nextIndex >= maxRawScan) || (candidates.count >= maxAccepted)
        let hitRawLimit = isComplete && (maxRawScan < count) && (candidates.count < maxAccepted)
        return CandidateChunkResult(
            nextIndex: nextIndex,
            maxRawScan: maxRawScan,
            totalCount: count,
            hitRawLimit: hitRawLimit,
            isComplete: isComplete,
            cancelled: false
        )
    }

    static func extractCandidates(
        from metadataQuery: NSMetadataQuery,
        limit: Int,
        isFromFilenameQuery: Bool = false,
        homeDirectory: String = NSHomeDirectory(),
        isCancelled: () -> Bool = { false }
    ) -> ExtractedCandidates {
        let count = metadataQuery.resultCount
        guard count > 0, limit > 0 else {
            return ExtractedCandidates(candidates: [], hitRawLimit: false, cancelled: false)
        }

        let maxAccepted = max(limit * 12, 300)
        var candidates: [SpotlightCandidate] = []
        candidates.reserveCapacity(min(maxAccepted, max(limit * 4, 64)))
        var seenPaths: Set<String> = []

        let chunk = extractCandidatesChunk(
            from: metadataQuery,
            startIndex: 0,
            chunkSize: maxRawScanLimit,
            maxAccepted: maxAccepted,
            isFromFilenameQuery: isFromFilenameQuery,
            homeDirectory: homeDirectory,
            candidates: &candidates,
            seenPaths: &seenPaths,
            isCancelled: isCancelled
        )
        if chunk.cancelled {
            return ExtractedCandidates(candidates: [], hitRawLimit: false, cancelled: true)
        }
        return ExtractedCandidates(candidates: candidates, hitRawLimit: chunk.hitRawLimit, cancelled: false)
    }

    static func mapMetadataItems(
        from metadataQuery: NSMetadataQuery,
        query: ParsedQuery,
        limit: Int,
        isFromFilenameQuery: Bool = false,
        homeDirectory: String = NSHomeDirectory(),
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> [SearchMatch] {
        let extracted = extractCandidates(
            from: metadataQuery,
            limit: limit,
            isFromFilenameQuery: isFromFilenameQuery,
            homeDirectory: homeDirectory
        )
        return rankSpotlightCandidates(
            extracted.candidates,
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
            case finalizing(CheckedContinuation<SpotlightSearchResponse, Never>)
            case cancelledBeforeAttach
            case finished
        }

        private let query: ParsedQuery
        private let predicate: NSPredicate
        private let limit: Int
        private let isFromFilenameQuery: Bool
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
        private var lastProgressCheckTime: CFAbsoluteTime = 0
        private var timeoutWorkItem: DispatchWorkItem?
        private var trailingProgressWorkItem: DispatchWorkItem?
        private var pendingProgressThreshold: Int?
        private var isProgressScanActive = false
        private var progressEpoch: UInt64 = 0

        init(
            query: ParsedQuery,
            predicate: NSPredicate,
            limit: Int,
            isFromFilenameQuery: Bool = false,
            timeoutSeconds: TimeInterval,
            homeDirectory: String = NSHomeDirectory(),
            queryFactory: @escaping @MainActor @Sendable () -> NSMetadataQuery = { NSMetadataQuery() }
        ) {
            self.query = query
            self.predicate = predicate
            self.limit = limit
            self.isFromFilenameQuery = isFromFilenameQuery
            self.timeoutSeconds = max(0, timeoutSeconds)
            self.homeDirectory = homeDirectory
            self.queryFactory = queryFactory
        }

        private func isCancelledOrFinished() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            switch state {
            case .cancelledBeforeAttach, .finished:
                return true
            case .pending, .attached, .finalizing:
                return false
            }
        }

        func attach(continuation: CheckedContinuation<SpotlightSearchResponse, Never>) -> Bool {
            lock.lock()
            switch state {
            case .pending:
                state = .attached(continuation)
                lock.unlock()
                return true
            case .cancelledBeforeAttach, .finished, .attached, .finalizing:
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
            case .cancelledBeforeAttach, .finished, .finalizing:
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
            lastProgressCheckTime = 0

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
            case .cancelledBeforeAttach, .finished, .finalizing:
                stillActive = false
            }
            lock.unlock()

            guard stillActive else {
                _ = detachAndStopOnMainActor()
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
            guard !isCancelledOrFinished(), let activeQuery = metadataQuery else { return }
            progressEpoch &+= 1
            let elapsed = now - startTime
            guard elapsed >= NSMetadataSpotlightBackend.earlyCompletionMinElapsedSeconds else {
                pendingProgressThreshold = max(pendingProgressThreshold ?? 0, earlyAcceptedThreshold)
                let delay = max(
                    0.001,
                    NSMetadataSpotlightBackend.earlyCompletionMinElapsedSeconds - elapsed
                )
                scheduleTrailingProgressCheckOnMainActor(delay: delay)
                return
            }

            if isProgressScanActive {
                pendingProgressThreshold = max(pendingProgressThreshold ?? 0, earlyAcceptedThreshold)
                return
            }

            if lastProgressCheckTime > 0
                && (now - lastProgressCheckTime) < NSMetadataSpotlightBackend.progressThrottleSeconds
            {
                pendingProgressThreshold = max(pendingProgressThreshold ?? 0, earlyAcceptedThreshold)
                let delay = max(
                    0.001,
                    NSMetadataSpotlightBackend.progressThrottleSeconds - (now - lastProgressCheckTime)
                )
                scheduleTrailingProgressCheckOnMainActor(delay: delay)
                return
            }

            beginProgressScanOnMainActor(
                activeQuery: activeQuery,
                earlyAcceptedThreshold: earlyAcceptedThreshold,
                now: now
            )
        }

        @MainActor
        private func scheduleTrailingProgressCheckOnMainActor(delay: TimeInterval) {
            guard trailingProgressWorkItem == nil, !isCancelledOrFinished() else { return }
            let workItem = DispatchWorkItem { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.trailingProgressWorkItem = nil
                    guard !self.isCancelledOrFinished(),
                          let activeQuery = self.metadataQuery,
                          !self.isProgressScanActive,
                          let threshold = self.pendingProgressThreshold
                    else {
                        return
                    }
                    self.pendingProgressThreshold = nil
                    self.beginProgressScanOnMainActor(
                        activeQuery: activeQuery,
                        earlyAcceptedThreshold: threshold,
                        now: CFAbsoluteTimeGetCurrent()
                    )
                }
            }
            trailingProgressWorkItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
        }

        @MainActor
        private func beginProgressScanOnMainActor(
            activeQuery: NSMetadataQuery,
            earlyAcceptedThreshold: Int,
            now: CFAbsoluteTime
        ) {
            trailingProgressWorkItem?.cancel()
            trailingProgressWorkItem = nil
            pendingProgressThreshold = nil
            lastProgressCheckTime = now
            isProgressScanActive = true

            runProgressScanChunkOnMainActor(
                activeQuery: activeQuery,
                startIndex: 0,
                seenPaths: [],
                acceptedIndices: [],
                acceptedCount: 0,
                earlyAcceptedThreshold: earlyAcceptedThreshold,
                scanEpoch: progressEpoch,
                lastObservedCount: 0,
                restartsRemaining: 2
            )
        }

        @MainActor
        private func schedulePendingProgressCheckIfNeeded() {
            guard pendingProgressThreshold != nil else { return }
            let remaining = max(
                0.001,
                NSMetadataSpotlightBackend.progressThrottleSeconds
                    - max(0, CFAbsoluteTimeGetCurrent() - lastProgressCheckTime)
            )
            scheduleTrailingProgressCheckOnMainActor(delay: remaining)
        }

        @MainActor
        private func runProgressScanChunkOnMainActor(
            activeQuery: NSMetadataQuery,
            startIndex: Int,
            seenPaths: Set<String>,
            acceptedIndices: [Int],
            acceptedCount: Int,
            earlyAcceptedThreshold: Int,
            scanEpoch: UInt64,
            lastObservedCount: Int,
            restartsRemaining: Int
        ) {
            guard !isCancelledOrFinished(), metadataQuery === activeQuery else {
                isProgressScanActive = false
                return
            }

            activeQuery.disableUpdates()
            let count = activeQuery.resultCount
            let upperBound = min(count, NSMetadataSpotlightBackend.maxRawScanLimit)

            var effectiveStart = startIndex
            var seen = seenPaths
            var indices = acceptedIndices
            var accepted = acceptedCount
            var effectiveEpoch = scanEpoch
            var remainingRestarts = restartsRemaining

            if effectiveStart > 0 && (scanEpoch != progressEpoch || count < lastObservedCount) {
                guard remainingRestarts > 0 else {
                    activeQuery.enableUpdates()
                    isProgressScanActive = false
                    schedulePendingProgressCheckIfNeeded()
                    return
                }
                remainingRestarts -= 1
                effectiveStart = 0
                seen = []
                indices = []
                accepted = 0
                effectiveEpoch = progressEpoch
            }

            let chunkEnd = min(upperBound, effectiveStart + NSMetadataSpotlightBackend.mainActorScanChunkSize)
            guard effectiveStart < chunkEnd else {
                activeQuery.enableUpdates()
                isProgressScanActive = false
                schedulePendingProgressCheckIfNeeded()
                return
            }

            let pathKey = kMDItemPath as String
            var wasCancelled = false

            // Re-evaluate a fresh filtered, deduplicated snapshot of live indices because
            // NSMetadataQuery permits removals and re-ordered insertions during gathering.
            for index in effectiveStart..<chunkEnd {
                if isCancelledOrFinished() {
                    wasCancelled = true
                    break
                }
                guard let mdItem = activeQuery.result(at: index) as? NSMetadataItem,
                      let path = mdItem.value(forAttribute: pathKey) as? String,
                      !path.isEmpty,
                      !NSMetadataSpotlightBackend.isNoisePath(path, homeDirectory: homeDirectory)
                else {
                    continue
                }
                if seen.insert(path).inserted {
                    indices.append(index)
                    accepted += 1
                    if accepted >= earlyAcceptedThreshold {
                        break
                    }
                }
            }

            if wasCancelled || isCancelledOrFinished() {
                isProgressScanActive = false
                activeQuery.enableUpdates()
                _ = detachAndStopOnMainActor()
                return
            }

            if accepted >= earlyAcceptedThreshold {
                var snapshotConfirmed = true
                if effectiveStart > 0 {
                    // Multi-chunk scans crossed enableUpdates(); verify accepted indices still
                    // hold distinct non-noise hits in the current frozen snapshot before stopping.
                    let currentCount = activeQuery.resultCount
                    var verifiedSeen: Set<String> = []
                    verifiedSeen.reserveCapacity(indices.count)
                    for idx in indices {
                        if isCancelledOrFinished() {
                            wasCancelled = true
                            break
                        }
                        guard idx < currentCount,
                              let mdItem = activeQuery.result(at: idx) as? NSMetadataItem,
                              let path = mdItem.value(forAttribute: pathKey) as? String,
                              !path.isEmpty,
                              !NSMetadataSpotlightBackend.isNoisePath(path, homeDirectory: homeDirectory)
                        else {
                            continue
                        }
                        verifiedSeen.insert(path)
                    }
                    if wasCancelled || isCancelledOrFinished() {
                        isProgressScanActive = false
                        activeQuery.enableUpdates()
                        _ = detachAndStopOnMainActor()
                        return
                    }
                    snapshotConfirmed = verifiedSeen.count >= earlyAcceptedThreshold
                        && effectiveEpoch == progressEpoch
                }

                if snapshotConfirmed {
                    isProgressScanActive = false
                    activeQuery.enableUpdates()
                    completeOnMainActor(
                        status: .complete,
                        collectResults: true,
                        earlyStopThreshold: earlyAcceptedThreshold
                    )
                    return
                }

                activeQuery.enableUpdates()
                if remainingRestarts > 0 {
                    let nextEpoch = progressEpoch
                    let nextRestarts = remainingRestarts - 1
                    DispatchQueue.main.async { [weak self] in
                        Task { @MainActor [weak self] in
                            self?.runProgressScanChunkOnMainActor(
                                activeQuery: activeQuery,
                                startIndex: 0,
                                seenPaths: [],
                                acceptedIndices: [],
                                acceptedCount: 0,
                                earlyAcceptedThreshold: earlyAcceptedThreshold,
                                scanEpoch: nextEpoch,
                                lastObservedCount: 0,
                                restartsRemaining: nextRestarts
                            )
                        }
                    }
                    return
                }
                isProgressScanActive = false
                schedulePendingProgressCheckIfNeeded()
                return
            }

            activeQuery.enableUpdates()

            if chunkEnd < upperBound {
                let updatedSeen = seen
                let updatedIndices = indices
                let updatedAccepted = accepted
                let updatedEpoch = effectiveEpoch
                let updatedCount = count
                let updatedRestarts = remainingRestarts
                DispatchQueue.main.async { [weak self] in
                    Task { @MainActor [weak self] in
                        self?.runProgressScanChunkOnMainActor(
                            activeQuery: activeQuery,
                            startIndex: chunkEnd,
                            seenPaths: updatedSeen,
                            acceptedIndices: updatedIndices,
                            acceptedCount: updatedAccepted,
                            earlyAcceptedThreshold: earlyAcceptedThreshold,
                            scanEpoch: updatedEpoch,
                            lastObservedCount: updatedCount,
                            restartsRemaining: updatedRestarts
                        )
                    }
                }
                return
            }

            isProgressScanActive = false
            schedulePendingProgressCheckIfNeeded()
        }

        func cancel() {
            lock.lock()
            let cont: CheckedContinuation<SpotlightSearchResponse, Never>?
            switch state {
            case .pending:
                state = .cancelledBeforeAttach
                cont = nil
            case let .attached(existing), let .finalizing(existing):
                state = .finished
                cont = existing
            case .cancelledBeforeAttach, .finished:
                cont = nil
            }
            let needsMainCleanup = startedOnMain && !cleanedUpOnMain
            lock.unlock()

            if needsMainCleanup {
                Task { @MainActor in
                    _ = self.detachAndStopOnMainActor()
                }
            }

            cont?.resume(returning: SpotlightSearchResponse(matches: [], status: .cancelled))
        }

        @MainActor
        func completeOnMainActor(
            status: SpotlightBackendStatus,
            collectResults: Bool,
            earlyStopThreshold: Int? = nil
        ) {
            lock.lock()
            guard case let .attached(cont) = state else {
                lock.unlock()
                _ = detachAndStopOnMainActor()
                return
            }
            state = .finalizing(cont)
            lock.unlock()

            // Detach observers and stop gathering BEFORE reading resultCount/mapping so pending
            // results flushed by stop() are included while activeQuery remains strongly retained.
            let activeQuery = detachAndStopOnMainActor()

            guard collectResults, let activeQuery else {
                finish(with: SpotlightSearchResponse(matches: [], status: status))
                return
            }

            let maxAccepted = max(limit * 12, 300)
            var candidates: [SpotlightCandidate] = []
            candidates.reserveCapacity(min(maxAccepted, max(limit * 4, 64)))
            runExtractionChunkOnMainActor(
                activeQuery: activeQuery,
                startIndex: 0,
                maxAccepted: maxAccepted,
                candidates: candidates,
                seenPaths: [],
                status: status,
                earlyStopThreshold: earlyStopThreshold
            )
        }

        @MainActor
        private func runExtractionChunkOnMainActor(
            activeQuery: NSMetadataQuery,
            startIndex: Int,
            maxAccepted: Int,
            candidates: [SpotlightCandidate],
            seenPaths: Set<String>,
            status: SpotlightBackendStatus,
            earlyStopThreshold: Int?
        ) {
            guard !isCancelledOrFinished() else { return }

            var updatedCandidates = candidates
            var updatedSeenPaths = seenPaths
            activeQuery.disableUpdates()
            let chunk = NSMetadataSpotlightBackend.extractCandidatesChunk(
                from: activeQuery,
                startIndex: startIndex,
                chunkSize: NSMetadataSpotlightBackend.mainActorScanChunkSize,
                maxAccepted: maxAccepted,
                isFromFilenameQuery: isFromFilenameQuery,
                homeDirectory: homeDirectory,
                candidates: &updatedCandidates,
                seenPaths: &updatedSeenPaths,
                isCancelled: { self.isCancelledOrFinished() }
            )
            activeQuery.enableUpdates()

            guard !chunk.cancelled, !isCancelledOrFinished() else {
                return
            }

            if !chunk.isComplete {
                let nextIndex = chunk.nextIndex
                let capturedCandidates = updatedCandidates
                let capturedSeenPaths = updatedSeenPaths
                DispatchQueue.main.async { [weak self] in
                    Task { @MainActor [weak self] in
                        self?.runExtractionChunkOnMainActor(
                            activeQuery: activeQuery,
                            startIndex: nextIndex,
                            maxAccepted: maxAccepted,
                            candidates: capturedCandidates,
                            seenPaths: capturedSeenPaths,
                            status: status,
                            earlyStopThreshold: earlyStopThreshold
                        )
                    }
                }
                return
            }

            let resolvedStatus: SpotlightBackendStatus
            if status == .complete {
                if chunk.hitRawLimit {
                    resolvedStatus = .partialLimit
                } else if let earlyStopThreshold, updatedCandidates.count < earlyStopThreshold {
                    // Pending removals flushed by NSMetadataQuery.stop() dropped accepted hits
                    // below the early-stop threshold before didFinishGathering fired.
                    resolvedStatus = .partialLimit
                } else {
                    resolvedStatus = .complete
                }
            } else {
                resolvedStatus = status
            }

            if updatedCandidates.isEmpty {
                finish(with: SpotlightSearchResponse(matches: [], status: resolvedStatus))
                return
            }

            let finalCandidates = updatedCandidates
            let query = self.query
            let limit = self.limit
            let homeDirectory = self.homeDirectory

            Task.detached(priority: .userInitiated) { [weak self] in
                guard let self, !self.isCancelledOrFinished() else { return }
                let ranked = NSMetadataSpotlightBackend.rankSpotlightCandidates(
                    finalCandidates,
                    query: query,
                    limit: limit,
                    homeDirectory: homeDirectory
                )
                guard !self.isCancelledOrFinished() else { return }
                self.finish(with: SpotlightSearchResponse(matches: ranked, status: resolvedStatus))
            }
        }

        private func finish(with response: SpotlightSearchResponse) {
            lock.lock()
            guard case let .finalizing(cont) = state else {
                lock.unlock()
                return
            }
            state = .finished
            lock.unlock()
            cont.resume(returning: response)
        }

        @MainActor
        @discardableResult
        private func detachAndStopOnMainActor() -> NSMetadataQuery? {
            lock.lock()
            if cleanedUpOnMain {
                lock.unlock()
                return nil
            }
            cleanedUpOnMain = true
            lock.unlock()

            timeoutWorkItem?.cancel()
            timeoutWorkItem = nil

            trailingProgressWorkItem?.cancel()
            trailingProgressWorkItem = nil
            pendingProgressThreshold = nil
            isProgressScanActive = false

            if let observer = progressObserver {
                NotificationCenter.default.removeObserver(observer)
                progressObserver = nil
            }

            if let observer = finishObserver {
                NotificationCenter.default.removeObserver(observer)
                finishObserver = nil
            }

            let activeQuery = metadataQuery
            metadataQuery = nil
            activeQuery?.stop()
            return activeQuery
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

// MARK: - Streaming Tab Coordinator

public struct SpotlightStreamUpdate: Sendable {
    public let matches: [SearchMatch]
    public let status: SpotlightBackendStatus
    public let metadataHitCount: Int
    public let elapsedMilliseconds: Double
    public let isFinal: Bool

    public init(
        matches: [SearchMatch],
        status: SpotlightBackendStatus,
        metadataHitCount: Int,
        elapsedMilliseconds: Double,
        isFinal: Bool
    ) {
        self.matches = matches
        self.status = status
        self.metadataHitCount = metadataHitCount
        self.elapsedMilliseconds = elapsedMilliseconds
        self.isFinal = isFinal
    }
}

public enum SpotlightTabCoordinator {
    private final class CancellationFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false

        var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }

        func cancel() {
            lock.lock()
            cancelled = true
            lock.unlock()
        }
    }

    @MainActor
    private final class StreamState {
        private let query: ParsedQuery
        private let limit: Int
        private let cancellation: CancellationFlag
        private let clock = ContinuousClock()
        private let start: ContinuousClock.Instant
        private let onUpdate: @MainActor (SpotlightStreamUpdate) -> Void

        var latestSettings: [SearchMatch] = []
        var settingsResolved = false
        var latestSpotlight: SpotlightSearchResponse
        var spotlightDone = false
        var spotlightCancelled = false
        var hasEmittedFinal = false

        init(
            query: ParsedQuery,
            limit: Int,
            cancellation: CancellationFlag,
            onUpdate: @escaping @MainActor (SpotlightStreamUpdate) -> Void
        ) {
            self.query = query
            self.limit = limit
            self.cancellation = cancellation
            self.start = clock.now
            self.onUpdate = onUpdate
            self.latestSpotlight = SpotlightSearchResponse(
                matches: [],
                status: query.kindFilter == .systemSetting ? .skipped : .complete
            )
        }

        private func elapsedMs() -> Double {
            let duration = start.duration(to: clock.now)
            return Double(duration.components.seconds) * 1_000.0
                + Double(duration.components.attoseconds) / 1_000_000_000_000_000.0
        }

        func emit(isFinal: Bool) {
            guard !cancellation.isCancelled, !Task.isCancelled, !spotlightCancelled, !hasEmittedFinal else {
                return
            }
            let merged = HybridRanker.merge(
                sourceMatches: [latestSettings, latestSpotlight.matches],
                limit: limit,
                kindFilter: query.kindFilter
            )
            if !isFinal && merged.isEmpty {
                return
            }
            guard !cancellation.isCancelled, !Task.isCancelled, !spotlightCancelled, !hasEmittedFinal else {
                return
            }
            if isFinal {
                hasEmittedFinal = true
            }
            onUpdate(
                SpotlightStreamUpdate(
                    matches: merged,
                    status: latestSpotlight.status,
                    metadataHitCount: latestSpotlight.matches.count,
                    elapsedMilliseconds: elapsedMs(),
                    isFinal: isFinal
                )
            )
        }
    }

    @MainActor
    public static func stream(
        query: ParsedQuery,
        limit: Int,
        searchSettings: @escaping @Sendable () async -> [SearchMatch],
        searchSpotlight: @escaping @Sendable (
            @escaping @Sendable (SpotlightSearchResponse) -> Void
        ) async -> SpotlightSearchResponse,
        onUpdate: @escaping @MainActor (SpotlightStreamUpdate) -> Void
    ) async {
        let cancellation = CancellationFlag()
        let state = StreamState(query: query, limit: limit, cancellation: cancellation, onUpdate: onUpdate)

        let settingsTask = Task {
            await searchSettings()
        }

        let spotlightTask = Task {
            await searchSpotlight { partial in
                guard !cancellation.isCancelled, partial.status != .cancelled else { return }
                Task { @MainActor in
                    guard !cancellation.isCancelled,
                          !Task.isCancelled,
                          !state.spotlightDone,
                          !state.spotlightCancelled,
                          partial.status != .cancelled
                    else {
                        return
                    }
                    state.latestSpotlight = partial
                    state.emit(isFinal: false)
                }
            }
        }

        let settingsDoneTask = Task { @MainActor in
            let settingsMatches = await settingsTask.value
            guard !cancellation.isCancelled, !Task.isCancelled, !state.spotlightCancelled else { return }
            state.latestSettings = settingsMatches
            state.settingsResolved = true
            if state.spotlightDone {
                state.emit(isFinal: true)
            } else {
                state.emit(isFinal: false)
            }
        }

        await withTaskCancellationHandler {
            let finalSpotlight = await spotlightTask.value

            guard !cancellation.isCancelled, !Task.isCancelled, finalSpotlight.status != .cancelled else {
                cancellation.cancel()
                state.spotlightCancelled = true
                settingsTask.cancel()
                settingsDoneTask.cancel()
                return
            }

            state.latestSpotlight = finalSpotlight
            state.spotlightDone = true

            if state.settingsResolved {
                state.emit(isFinal: true)
            } else {
                state.emit(isFinal: false)
                await settingsDoneTask.value
                guard !cancellation.isCancelled, !Task.isCancelled, !state.spotlightCancelled else { return }
                if !state.hasEmittedFinal {
                    state.emit(isFinal: true)
                }
            }
        } onCancel: {
            cancellation.cancel()
            settingsTask.cancel()
            spotlightTask.cancel()
            settingsDoneTask.cancel()
        }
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
        await searchStreaming(query: query, limit: limit, onPartial: { _ in })
    }

    public func searchStreaming(
        query: ParsedQuery,
        limit: Int,
        onPartial: @Sendable (SpotlightSearchResponse) -> Void
    ) async -> SpotlightSearchResponse {
        guard !Task.isCancelled else {
            return SpotlightSearchResponse(matches: [], status: .cancelled)
        }
        if query.kindFilter == .systemSetting {
            return SpotlightSearchResponse(matches: [], status: .skipped)
        }
        guard limit > 0, !query.trimmed.isEmpty else {
            return SpotlightSearchResponse(matches: [], status: .complete)
        }
        return await backend.searchStreaming(query: query, limit: limit, onPartial: onPartial)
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
