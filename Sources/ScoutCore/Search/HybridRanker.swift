import Foundation

/// Combines lexical fuzzy scores, semantic vector cosine similarity, decayed frecency,
/// and application boosts into a single deterministic ranking.
public enum HybridRanker {
    public struct CandidateSignals: Sendable {
        public let item: IndexedItem
        public let lexical: FuzzyMatcher.MatchResult?
        public let semanticSimilarity: Float?
        public let frecency: Double

        public init(
            item: IndexedItem,
            lexical: FuzzyMatcher.MatchResult?,
            semanticSimilarity: Float?,
            frecency: Double
        ) {
            self.item = item
            self.lexical = lexical
            self.semanticSimilarity = semanticSimilarity
            self.frecency = frecency
        }
    }

    public struct Weights: Sendable {
        public let lexicalWeight: Double
        public let semanticWeight: Double
        public let semanticThreshold: Float
        public let frecencyWeight: Double
        public let applicationBoost: Double
        public let applicationExactOrPrefixBoost: Double

        public static let `default` = Weights()

        public init(
            lexicalWeight: Double = 1.0,
            semanticWeight: Double = 260.0,
            semanticThreshold: Float = 0.36,
            frecencyWeight: Double = 140.0,
            applicationBoost: Double = 65.0,
            applicationExactOrPrefixBoost: Double = 110.0
        ) {
            self.lexicalWeight = lexicalWeight
            self.semanticWeight = semanticWeight
            self.semanticThreshold = semanticThreshold
            self.frecencyWeight = frecencyWeight
            self.applicationBoost = applicationBoost
            self.applicationExactOrPrefixBoost = applicationExactOrPrefixBoost
        }
    }

    private struct MergeKey: Hashable {
        let path: String
        let matchSource: MatchSource?
        let snippet: String?
    }

    private static let lexicalSemanticTieBreakFloor: Double = 0.25
    private static let lexicalSemanticTieBreakScale: Double = 90.0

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

            // Never allow pure frecency to surface unrelated items.
            guard hasLexical || passesSemanticThreshold else { continue }

            let lexicalScore = (candidate.lexical?.score ?? 0) * weights.lexicalWeight

            let semanticScore: Double
            if let sim = finiteSim {
                if sim >= weights.semanticThreshold {
                    semanticScore = max(0, Double(sim)) * weights.semanticWeight
                } else if hasLexical {
                    semanticScore = max(0, Double(sim) - lexicalSemanticTieBreakFloor)
                        * lexicalSemanticTieBreakScale
                } else {
                    semanticScore = 0
                }
            } else {
                semanticScore = 0
            }

            let safeFrecency = sanitizedFrecency(candidate.frecency)
            let frecencyScore = log1p(safeFrecency) * weights.frecencyWeight

            let appBoost: Double
            if let lexical = candidate.lexical, candidate.item.kind == .application {
                appBoost = lexical.isExactOrPrefix
                    ? weights.applicationExactOrPrefixBoost
                    : weights.applicationBoost
            } else {
                appBoost = 0
            }

            let finalScore = lexicalScore + semanticScore + frecencyScore + appBoost

            let matchSource: MatchSource
            if hasLexical {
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
                let key: MergeKey
                switch match.matchSource {
                case .fileContent:
                    key = MergeKey(
                        path: match.item.path,
                        matchSource: .fileContent,
                        snippet: match.snippet
                    )
                case .systemSetting:
                    key = MergeKey(
                        path: match.actionURL ?? match.item.path,
                        matchSource: .systemSetting,
                        snippet: nil
                    )
                case .application, .filename, .semanticFilename:
                    key = MergeKey(
                        path: match.item.path,
                        matchSource: nil,
                        snippet: nil
                    )
                }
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

    // MARK: - Helpers

    private static func rankEmptyQuery(
        candidates: [CandidateSignals],
        limit: Int,
        weights: Weights
    ) -> [SearchMatch] {
        let sorted = candidates.sorted { lhs, rhs in
            let lFrec = sanitizedFrecency(lhs.frecency)
            let rFrec = sanitizedFrecency(rhs.frecency)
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
            let safeFrecency = sanitizedFrecency(candidate.frecency)
            let frecencyScore = safeFrecency > 0 ? log1p(safeFrecency) * weights.frecencyWeight : 0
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

        return CandidateSignals(
            item: item,
            lexical: lexical,
            semanticSimilarity: semanticSimilarity,
            frecency: frecency
        )
    }

    private static func compareRankedMatches(_ lhs: SearchMatch, _ rhs: SearchMatch) -> Bool {
        if lhs.score != rhs.score {
            return lhs.score > rhs.score
        }
        if lhs.lexicalScore != rhs.lexicalScore {
            return lhs.lexicalScore > rhs.lexicalScore
        }
        let lNameCount = lhs.item.name.utf8.count
        let rNameCount = rhs.item.name.utf8.count
        if lNameCount != rNameCount {
            return lNameCount < rNameCount
        }
        if lhs.item.lowercasePath != rhs.item.lowercasePath {
            return lhs.item.lowercasePath < rhs.item.lowercasePath
        }
        return (lhs.snippet ?? "") < (rhs.snippet ?? "")
    }

    private static func isBetterMergedMatch(_ candidate: SearchMatch, than existing: SearchMatch) -> Bool {
        if candidate.score != existing.score {
            return candidate.score > existing.score
        }
        if candidate.lexicalScore != existing.lexicalScore {
            return candidate.lexicalScore > existing.lexicalScore
        }
        return candidate.item.name.utf8.count < existing.item.name.utf8.count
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
