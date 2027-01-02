import Foundation

/// Combines lexical fuzzy scores, semantic vector cosine similarity, decayed frecency,
/// and application boosts into a single deterministic ranking.
public enum HybridRanker {
    public struct CandidateSignals: Sendable {
        public let item: IndexedItem
        public let lexical: FuzzyMatcher.MatchResult?
        public let semanticSimilarity: Float?
        public let frecency: Double
        public let frecencySignal: FrecencySignal?

        public init(
            item: IndexedItem,
            lexical: FuzzyMatcher.MatchResult?,
            semanticSimilarity: Float?,
            frecency: Double,
            frecencySignal: FrecencySignal? = nil
        ) {
            self.item = item
            self.lexical = lexical
            self.semanticSimilarity = semanticSimilarity
            self.frecency = frecency
            self.frecencySignal = frecencySignal
        }
    }

    public struct Weights: Sendable {
        public let lexicalWeight: Double
        public let semanticWeight: Double
        public let lexicalSemanticWeight: Double
        public let semanticThreshold: Float
        public let frecencyWeight: Double
        public let exactPhraseBaseBoost: Double
        public let exactPhraseScoreWeight: Double
        public let exactPhraseRecencyWeight: Double
        public let prefixPhraseWeight: Double
        public let globalFrecencyWeight: Double
        public let applicationBoost: Double
        public let applicationExactOrPrefixBoost: Double
        public let applicationExactNameBoost: Double

        public static let `default` = Weights()

        public init(
            lexicalWeight: Double = 1.0,
            semanticWeight: Double = 260.0,
            semanticThreshold: Float = 0.36,
            frecencyWeight: Double = 140.0,
            applicationBoost: Double = 110.0,
            applicationExactOrPrefixBoost: Double = 280.0,
            lexicalSemanticWeight: Double = 55.0,
            exactPhraseBaseBoost: Double = 240.0,
            exactPhraseScoreWeight: Double = 240.0,
            exactPhraseRecencyWeight: Double = 620.0,
            prefixPhraseWeight: Double = 160.0,
            globalFrecencyWeight: Double = 40.0,
            applicationExactNameBoost: Double = 440.0
        ) {
            self.lexicalWeight = lexicalWeight
            self.semanticWeight = semanticWeight
            self.lexicalSemanticWeight = lexicalSemanticWeight
            self.semanticThreshold = semanticThreshold
            self.frecencyWeight = frecencyWeight
            self.exactPhraseBaseBoost = exactPhraseBaseBoost
            self.exactPhraseScoreWeight = exactPhraseScoreWeight
            self.exactPhraseRecencyWeight = exactPhraseRecencyWeight
            self.prefixPhraseWeight = prefixPhraseWeight
            self.globalFrecencyWeight = globalFrecencyWeight
            self.applicationBoost = applicationBoost
            self.applicationExactOrPrefixBoost = applicationExactOrPrefixBoost
            self.applicationExactNameBoost = applicationExactNameBoost
        }
    }

    private struct MergeKey: Hashable {
        let path: String
        let matchSource: MatchSource?
        let snippet: String?
    }

    private static let lexicalSemanticTieBreakFloor: Double = 0.25

    public static func frecencyBoost(for signal: FrecencySignal, weights: Weights = .default) -> Double {
        let scale = weights.frecencyWeight / Weights.default.frecencyWeight
        guard scale.isFinite, scale > 0 else { return 0 }
        let exactScore = sanitizedFrecency(signal.exactPhraseScore)
        let exactRecency = sanitizedFrecency(signal.exactPhraseRecency)
        let prefixScore = sanitizedFrecency(signal.prefixPhraseScore)
        let globalScore = sanitizedFrecency(signal.globalScore)
        let exactLatch = exactScore > 0 ? min(1.0, exactScore * 4.0) * weights.exactPhraseBaseBoost : 0
        return (exactLatch
            + log1p(exactScore) * weights.exactPhraseScoreWeight
            + exactRecency * weights.exactPhraseRecencyWeight
            + log1p(prefixScore) * weights.prefixPhraseWeight
            + log1p(globalScore) * weights.globalFrecencyWeight) * scale
    }

    public static func rank(
        candidates: [CandidateSignals],
        query: ParsedQuery,
        limit: Int,
        weights: Weights = .default
    ) -> [SearchMatch] {
        guard limit > 0, !candidates.isEmpty else { return [] }

        let deduplicated = deduplicate(candidates: candidates, kindFilter: query.kindFilter)
        guard !deduplicated.isEmpty else { return [] }

        if query.lowercase.isEmpty {
            return rankEmptyQuery(candidates: deduplicated, limit: limit, weights: weights)
        }

        var matches: [SearchMatch] = []
        matches.reserveCapacity(min(deduplicated.count, limit * 2))

        for candidate in deduplicated {
            let finiteSim = finiteSimilarity(candidate.semanticSimilarity)
            let hasLexical = candidate.lexical != nil
            let passesSemanticThreshold = (finiteSim ?? -Float.infinity) >= weights.semanticThreshold
            let hasExactPhraseSelection = sanitizedFrecency(candidate.frecencySignal?.exactPhraseScore ?? 0) > 1e-4

            // Pure global frecency never admits unrelated items; exact-phrase selections stay eligible.
            guard hasLexical || passesSemanticThreshold || hasExactPhraseSelection else { continue }

            let lexicalScore = (candidate.lexical?.score ?? 0) * weights.lexicalWeight
            let semanticScore: Double
            if hasLexical {
                semanticScore = finiteSim.map {
                    max(0, Double($0) - Self.lexicalSemanticTieBreakFloor) * weights.lexicalSemanticWeight
                } ?? 0
            } else if passesSemanticThreshold, let sim = finiteSim {
                semanticScore = max(0, Double(sim)) * weights.semanticWeight
            } else {
                semanticScore = 0
            }

            let frecencyScore = candidate.frecencySignal.map { Self.frecencyBoost(for: $0, weights: weights) }
                ?? (log1p(sanitizedFrecency(candidate.frecency)) * weights.frecencyWeight)

            let appBoost: Double
            if !hasExactPhraseSelection, let lexical = candidate.lexical, candidate.item.kind == .application {
                if lexical.isExactOrPrefix, Self.isExactApplicationName(candidate.item, queryLowercase: query.lowercase) {
                    appBoost = weights.applicationExactNameBoost
                } else if lexical.isExactOrPrefix {
                    appBoost = weights.applicationExactOrPrefixBoost
                } else {
                    appBoost = weights.applicationBoost
                }
            } else {
                appBoost = 0
            }

            let finalScore = lexicalScore + semanticScore + frecencyScore + appBoost

            let matchSource: MatchSource
            if hasLexical || !passesSemanticThreshold {
                matchSource = defaultMatchSource(for: candidate.item.kind)
            } else {
                matchSource = .semanticFilename
            }

            matches.append(
                SearchMatch(
                    id: candidate.item.path,
                    item: candidate.item,
                    score: finalScore,
                    lexicalScore: lexicalScore,
                    semanticScore: semanticScore,
                    frecencyScore: frecencyScore,
                    matchedRanges: candidate.lexical?.matchedRanges ?? [],
                    snippet: nil,
                    matchSource: matchSource
                )
            )
        }

        matches.sort(by: compareRankedMatches)
        if matches.count > limit {
            return Array(matches.prefix(limit))
        }
        return matches
    }

    /// Merges results from multiple `SearchSource` implementations, deduplicating by
    /// `(item.path, matchSource == .fileContent ? snippet : nil)` and keeping highest score.
    public static func merge(
        sourceMatches: [[SearchMatch]],
        limit: Int,
        kindFilter: ItemKind? = nil
    ) -> [SearchMatch] {
        guard limit > 0, !sourceMatches.isEmpty else { return [] }

        var bestByKey: [MergeKey: SearchMatch] = [:]
        for group in sourceMatches {
            for match in group {
                if let kindFilter, match.item.kind != kindFilter {
                    continue
                }
                let key = mergeKey(for: match)
                if let existing = bestByKey[key] {
                    if isBetterMergedMatch(match, than: existing) {
                        bestByKey[key] = match
                    }
                } else {
                    bestByKey[key] = match
                }
            }
        }

        guard !bestByKey.isEmpty else { return [] }

        var merged = Array(bestByKey.values)
        merged.sort(by: compareRankedMatches)
        if merged.count > limit {
            return Array(merged.prefix(limit))
        }
        return merged
    }

    /// Deduplicates a single source's matches using the same key as `merge`,
    /// keeping the best duplicate while preserving the source's ordering.
    public static func deduplicatePreservingOrder(
        _ matches: [SearchMatch],
        limit: Int,
        kindFilter: ItemKind? = nil
    ) -> [SearchMatch] {
        guard limit > 0, !matches.isEmpty else { return [] }

        var result: [SearchMatch] = []
        result.reserveCapacity(min(matches.count, limit))
        var indexByKey: [MergeKey: Int] = [:]
        indexByKey.reserveCapacity(matches.count)

        for match in matches {
            if let kindFilter, match.item.kind != kindFilter {
                continue
            }
            let key = mergeKey(for: match)
            if let existingIndex = indexByKey[key] {
                if isBetterMergedMatch(match, than: result[existingIndex]) {
                    result[existingIndex] = match
                }
            } else {
                indexByKey[key] = result.count
                result.append(match)
            }
        }

        if result.count > limit {
            return Array(result.prefix(limit))
        }
        return result
    }

    // MARK: - Helpers

    private static func mergeKey(for match: SearchMatch) -> MergeKey {
        switch match.matchSource {
        case .fileContent:
            return MergeKey(
                path: match.item.path,
                matchSource: .fileContent,
                snippet: match.snippet
            )
        case .systemSetting:
            return MergeKey(
                path: match.id,
                matchSource: .systemSetting,
                snippet: nil
            )
        case .application, .filename, .semanticFilename:
            return MergeKey(
                path: match.item.path,
                matchSource: nil,
                snippet: nil
            )
        }
    }

    private static func rankEmptyQuery(
        candidates: [CandidateSignals],
        limit: Int,
        weights: Weights
    ) -> [SearchMatch] {
        let sorted = candidates.sorted { lhs, rhs in
            let lFrec = sanitizedFrecency(lhs.frecencySignal?.globalScore ?? lhs.frecency)
            let rFrec = sanitizedFrecency(rhs.frecencySignal?.globalScore ?? rhs.frecency)
            let lHasFrec = lFrec > 0
            let rHasFrec = rFrec > 0

            if lHasFrec != rHasFrec {
                return lHasFrec
            }
            if lHasFrec && lFrec != rFrec {
                return lFrec > rFrec
            }

            let lIsApp = lhs.item.kind == .application
            let rIsApp = rhs.item.kind == .application
            if lIsApp != rIsApp {
                return lIsApp
            }

            if lhs.item.modifiedAt != rhs.item.modifiedAt {
                return lhs.item.modifiedAt > rhs.item.modifiedAt
            }

            if lhs.item.lowercaseName != rhs.item.lowercaseName {
                return lhs.item.lowercaseName < rhs.item.lowercaseName
            }

            return lhs.item.lowercasePath < rhs.item.lowercasePath
        }

        let top = sorted.prefix(limit)
        return top.map { candidate in
            let safeFrecency = sanitizedFrecency(candidate.frecencySignal?.globalScore ?? candidate.frecency)
            let weight = candidate.frecencySignal != nil ? weights.globalFrecencyWeight : weights.frecencyWeight
            let frecencyScore = safeFrecency > 0 ? log1p(safeFrecency) * weight : 0
            return SearchMatch(
                id: candidate.item.path,
                item: candidate.item,
                score: frecencyScore,
                lexicalScore: 0,
                semanticScore: 0,
                frecencyScore: frecencyScore,
                matchedRanges: [],
                snippet: nil,
                matchSource: defaultMatchSource(for: candidate.item.kind)
            )
        }
    }

    private static func defaultMatchSource(for kind: ItemKind) -> MatchSource {
        switch kind {
        case .application:
            return .application
        case .systemSetting:
            return .systemSetting
        case .folder, .file:
            return .filename
        }
    }

    private static func deduplicate(
        candidates: [CandidateSignals],
        kindFilter: ItemKind?
    ) -> [CandidateSignals] {
        var byPath: [String: CandidateSignals] = [:]
        byPath.reserveCapacity(candidates.count)

        for candidate in candidates {
            if let filter = kindFilter, candidate.item.kind != filter {
                continue
            }

            let key = candidate.item.path
            if let existing = byPath[key] {
                byPath[key] = mergeSignals(existing, candidate)
            } else {
                byPath[key] = candidate
            }
        }

        return Array(byPath.values)
    }

    private static func mergeSignals(
        _ existing: CandidateSignals,
        _ incoming: CandidateSignals
    ) -> CandidateSignals {
        let item = existing.item.id != 0 ? existing.item : incoming.item

        let lexical: FuzzyMatcher.MatchResult?
        switch (existing.lexical, incoming.lexical) {
        case let (a?, b?):
            if b.score > a.score {
                lexical = b
            } else if b.score == a.score && b.isExactOrPrefix && !a.isExactOrPrefix {
                lexical = b
            } else {
                lexical = a
            }
        case let (a?, nil):
            lexical = a
        case let (nil, b?):
            lexical = b
        case (nil, nil):
            lexical = nil
        }

        let semanticSimilarity: Float?
        switch (finiteSimilarity(existing.semanticSimilarity), finiteSimilarity(incoming.semanticSimilarity)) {
        case let (a?, b?):
            semanticSimilarity = max(a, b)
        case let (a?, nil):
            semanticSimilarity = a
        case let (nil, b?):
            semanticSimilarity = b
        case (nil, nil):
            semanticSimilarity = nil
        }

        let frecency = max(sanitizedFrecency(existing.frecency), sanitizedFrecency(incoming.frecency))
        let frecencySignal: FrecencySignal?
        switch (existing.frecencySignal, incoming.frecencySignal) {
        case let (a?, b?):
            frecencySignal = FrecencySignal(
                exactPhraseScore: max(sanitizedFrecency(a.exactPhraseScore), sanitizedFrecency(b.exactPhraseScore)),
                exactPhraseRecency: max(sanitizedFrecency(a.exactPhraseRecency), sanitizedFrecency(b.exactPhraseRecency)),
                prefixPhraseScore: max(sanitizedFrecency(a.prefixPhraseScore), sanitizedFrecency(b.prefixPhraseScore)),
                globalScore: max(sanitizedFrecency(a.globalScore), sanitizedFrecency(b.globalScore))
            )
        case let (a?, nil): frecencySignal = a
        case let (nil, b?): frecencySignal = b
        case (nil, nil): frecencySignal = nil
        }

        return CandidateSignals(
            item: item,
            lexical: lexical,
            semanticSimilarity: semanticSimilarity,
            frecency: frecency,
            frecencySignal: frecencySignal
        )
    }

    private static func compareCoreRank(_ lhs: SearchMatch, _ rhs: SearchMatch) -> Bool? {
        if lhs.score != rhs.score { return lhs.score > rhs.score }
        if lhs.lexicalScore != rhs.lexicalScore { return lhs.lexicalScore > rhs.lexicalScore }
        let lIsApp = lhs.item.kind == .application
        let rIsApp = rhs.item.kind == .application
        if lIsApp != rIsApp { return lIsApp }
        if lhs.item.modifiedAt != rhs.item.modifiedAt { return lhs.item.modifiedAt > rhs.item.modifiedAt }
        let lNameCount = lhs.item.name.utf8.count
        let rNameCount = rhs.item.name.utf8.count
        if lNameCount != rNameCount { return lNameCount < rNameCount }
        return nil
    }

    private static func compareRankedMatches(_ lhs: SearchMatch, _ rhs: SearchMatch) -> Bool {
        if let result = compareCoreRank(lhs, rhs) { return result }
        if lhs.item.lowercasePath != rhs.item.lowercasePath {
            return lhs.item.lowercasePath < rhs.item.lowercasePath
        }
        return (lhs.snippet ?? "") < (rhs.snippet ?? "")
    }

    private static func isBetterMergedMatch(_ candidate: SearchMatch, than existing: SearchMatch) -> Bool {
        compareCoreRank(candidate, existing) ?? false
    }

    private static func isExactApplicationName(_ item: IndexedItem, queryLowercase: String) -> Bool {
        if item.lowercaseName == queryLowercase {
            return true
        }
        return item.ext == "app" && item.stem.lowercased() == queryLowercase
    }

    @inline(__always)
    private static func sanitizedFrecency(_ value: Double) -> Double {
        (value.isFinite && value > 0) ? value : 0
    }

    @inline(__always)
    private static func finiteSimilarity(_ value: Float?) -> Float? {
        guard let value, value.isFinite else { return nil }
        return value
    }
}
