import Foundation

public final class IndexedFileSearchSource: SearchSource, @unchecked Sendable {
    public let sourceID: String = "indexed-files"

    public let trigramIndex: TrigramIndex
    public let vectorIndex: VectorIndex
    public let embedder: any TextEmbedder
    public let database: IndexDatabase
    public let weights: HybridRanker.Weights
    public let enableVectorSearch: Bool

    public init(
        trigramIndex: TrigramIndex,
        vectorIndex: VectorIndex,
        embedder: any TextEmbedder,
        database: IndexDatabase,
        weights: HybridRanker.Weights = .default,
        enableVectorSearch: Bool = true
    ) {
        self.trigramIndex = trigramIndex
        self.vectorIndex = vectorIndex
        self.embedder = embedder
        self.database = database
        self.weights = weights
        self.enableVectorSearch = enableVectorSearch
    }

    public func search(query: ParsedQuery, limit: Int) async -> [SearchMatch] {
        guard limit > 0 else { return [] }

        let lexicalCandidates = trigramIndex.candidates(
            for: query,
            maxCandidates: max(limit * 16, 400)
        )

        if query.lowercase.isEmpty {
            let frecency = (try? database.loadFrecencyScores(queryPrefix: "")) ?? [:]
            let signals = lexicalCandidates.map { candidate in
                HybridRanker.CandidateSignals(
                    item: candidate.item,
                    lexical: nil,
                    semanticSimilarity: nil,
                    frecency: frecency[candidate.item.path] ?? 0
                )
            }
            return HybridRanker.rank(
                candidates: signals,
                query: query,
                limit: limit,
                weights: weights
            )
        }

        var merged: [String: (item: IndexedItem, lexical: FuzzyMatcher.MatchResult?, semantic: Float?)] = [:]
        merged.reserveCapacity(lexicalCandidates.count)

        let prepared = FuzzyMatcher.prepare(query)
        for candidate in lexicalCandidates {
            guard let match = FuzzyMatcher.score(prepared: prepared, item: candidate.item) else {
                continue
            }
            if let existing = merged[candidate.item.path],
               let prevLexical = existing.lexical,
               prevLexical.score > match.score
                || (prevLexical.score == match.score && prevLexical.isExactOrPrefix && !match.isExactOrPrefix)
            {
                continue
            }
            merged[candidate.item.path] = (item: candidate.item, lexical: match, semantic: nil)
        }

        if enableVectorSearch && vectorIndex.count > 0,
           let queryVector = embedder.embed(text: query.trimmed)
        {
            let minSimilarity = min(weights.semanticThreshold, 0.25)
            let hits = vectorIndex.search(
                queryVector: queryVector,
                topK: max(limit * 6, 80),
                minSimilarity: minSimilarity
            )

            let resolvedItems = trigramIndex.items(forIDs: hits.map(\.itemID))
            for hit in hits {
                guard let item = resolvedItems[hit.itemID] else { continue }
                if let kindFilter = query.kindFilter, item.kind != kindFilter { continue }

                if var existing = merged[item.path] {
                    if let prevSemantic = existing.semantic {
                        existing.semantic = max(prevSemantic, hit.similarity)
                    } else {
                        existing.semantic = hit.similarity
                    }
                    merged[item.path] = existing
                } else if hit.similarity >= weights.semanticThreshold {
                    merged[item.path] = (item: item, lexical: nil, semantic: hit.similarity)
                }
            }
        }

        guard !merged.isEmpty else { return [] }

        let frecency = (try? database.loadFrecencyScores(queryPrefix: query.lowercase)) ?? [:]
        let signals = merged.values.map { entry in
            HybridRanker.CandidateSignals(
                item: entry.item,
                lexical: entry.lexical,
                semanticSimilarity: entry.semantic,
                frecency: frecency[entry.item.path] ?? 0
            )
        }

        return HybridRanker.rank(
            candidates: signals,
            query: query,
            limit: limit,
            weights: weights
        )
    }
}
