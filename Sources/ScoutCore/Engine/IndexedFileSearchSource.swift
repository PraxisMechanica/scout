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
        if query.lowercase.isEmpty && query.kindFilter == nil {
            return []
        }

        let lexicalCandidates = trigramIndex.candidates(
            for: query,
            maxCandidates: max(limit * 16, 400)
        )

        if query.lowercase.isEmpty {
            let frecencySignals = (try? database.loadFrecencySignals(
                queryPrefix: "",
                topGlobalLimit: max(limit * 4, 100)
            )) ?? [:]
            var seenPaths = Set<String>(lexicalCandidates.map(\.item.path))
            var signals = lexicalCandidates.map { candidate in
                let signal = frecencySignals[candidate.item.path] ?? .zero
                return HybridRanker.CandidateSignals(
                    item: candidate.item,
                    lexical: nil,
                    semanticSimilarity: nil,
                    frecency: signal.globalScore,
                    frecencySignal: signal
                )
            }
            let missingGlobal = frecencySignals.compactMap { path, signal in
                signal.globalScore > 0 && seenPaths.insert(path).inserted ? path : nil
            }
            for (path, item) in trigramIndex.items(forPaths: missingGlobal) {
                if let kindFilter = query.kindFilter, item.kind != kindFilter { continue }
                let signal = frecencySignals[path] ?? .zero
                signals.append(
                    HybridRanker.CandidateSignals(
                        item: item,
                        lexical: nil,
                        semanticSimilarity: nil,
                        frecency: signal.globalScore,
                        frecencySignal: signal
                    )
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

        let hybridEmbedder = embedder as? HybridWordEmbedder
        let isHybridWordEmbedder = embedder.dimension == HybridWordEmbedder.totalDim
            && (hybridEmbedder != nil || embedder.modelID.hasPrefix("hybrid-nlword-"))

        let tokenProfiles = isHybridWordEmbedder
            ? HybridWordEmbedder.profileQueryTokens(query.trimmed, using: hybridEmbedder)
            : []

        let requiredOOVTerms: [TrigramIndex.StemMatchTerm] = isHybridWordEmbedder
            ? tokenProfiles.compactMap { profile in
                (!profile.isInVocabulary || profile.hasDigits || profile.hasSeparators)
                    ? TrigramIndex.StemMatchTerm(
                        rawTerm: profile.term,
                        hasDigits: profile.hasDigits,
                        hasSeparators: profile.hasSeparators
                    )
                    : nil
            }
            : []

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
            let topK = max(limit * 6, 80)
            let minSimilarity = min(weights.semanticThreshold, 0.25)
            let queryHasSemanticBlock = !isHybridWordEmbedder || HybridWordEmbedder.hasSemanticSignal(in: queryVector)
            let hasOOVTokens = !requiredOOVTerms.isEmpty
            let effectiveSemanticThreshold = queryHasSemanticBlock
                ? weights.semanticThreshold
                : max(weights.semanticThreshold, 0.36)
            var hitScoresByID: [Int64: Float] = [:]

            if isHybridWordEmbedder {
                let requireAlphabeticStem = !hasOOVTokens || tokenProfiles.contains {
                    $0.isInVocabulary || (!$0.hasDigits && !$0.hasSeparators && PathTokenizer.hasAlphabeticWordToken($0.term))
                }
                let runNgramSlice = hasOOVTokens && vectorIndex.dimension == HybridWordEmbedder.totalDim
                let ngramMinSimilarity = max(weights.semanticThreshold, 0.36)

                // Fast exact path for selective OOV/mixed queries: gather eligible IDs in one
                // contiguous stem-profile pass and score only those rows.
                let fullHits: [VectorHit]
                let ngramHits: [VectorHit]
                if hasOOVTokens,
                   let eligibleIDs = trigramIndex.eligibleItemIDs(
                       requiredOOVTerms: requiredOOVTerms,
                       requireAlphabeticStem: requireAlphabeticStem,
                       kindFilter: query.kindFilter,
                       limit: 256
                   )
                {
                    fullHits = eligibleIDs.isEmpty ? [] : vectorIndex.search(
                        queryVector: queryVector, itemIDs: eligibleIDs, topK: topK, minSimilarity: minSimilarity
                    )
                    ngramHits = (eligibleIDs.isEmpty || !runNgramSlice) ? [] : vectorIndex.searchNgramSlice(
                        queryVector: queryVector, offset: HybridWordEmbedder.ngramOffset,
                        length: HybridWordEmbedder.ngramDim, itemIDs: eligibleIDs,
                        topK: topK, minSimilarity: ngramMinSimilarity
                    )
                } else {
                    (fullHits, ngramHits) = trigramIndex.withStemEligibility(
                        requiredOOVTerms: requiredOOVTerms,
                        requireAlphabeticStem: requireAlphabeticStem,
                        kindFilter: query.kindFilter
                    ) { isEligible in
                        let full = vectorIndex.search(queryVector: queryVector, topK: topK, minSimilarity: minSimilarity, where: isEligible)
                        let ngram = runNgramSlice
                            ? vectorIndex.searchNgramSlice(
                                queryVector: queryVector, offset: HybridWordEmbedder.ngramOffset,
                                length: HybridWordEmbedder.ngramDim, topK: topK,
                                minSimilarity: ngramMinSimilarity, where: isEligible
                            )
                            : []
                        return (full, ngram)
                    }
                }
                for hit in fullHits + ngramHits {
                    hitScoresByID[hit.itemID] = max(hitScoresByID[hit.itemID] ?? hit.similarity, hit.similarity)
                }
            } else {
                // Non-hybrid / custom embedder path: do not assume 368-dim hybrid layout.
                let hits = trigramIndex.withStemEligibility(
                    requiredOOVTerms: [], requireAlphabeticStem: false, kindFilter: query.kindFilter
                ) { isEligible in
                    vectorIndex.search(queryVector: queryVector, topK: topK, minSimilarity: minSimilarity, where: isEligible)
                }
                for hit in hits {
                    hitScoresByID[hit.itemID] = max(hitScoresByID[hit.itemID] ?? hit.similarity, hit.similarity)
                }
            }

            if !hitScoresByID.isEmpty {
                let resolvedItems = trigramIndex.items(forIDs: Array(hitScoresByID.keys))
                for (itemID, similarity) in hitScoresByID {
                    guard let item = resolvedItems[itemID] else { continue }
                    if let kindFilter = query.kindFilter, item.kind != kindFilter { continue }
                    if var existing = merged[item.path] {
                        existing.semantic = existing.semantic.map { max($0, similarity) } ?? similarity
                        merged[item.path] = existing
                    } else if similarity >= effectiveSemanticThreshold {
                        if !queryHasSemanticBlock && !hasOOVTokens {
                            guard PathTokenizer.sharesCharacterNgram(query: query.lowercase, name: item.stem) else { continue }
                        }
                        merged[item.path] = (item: item, lexical: nil, semantic: similarity)
                    }
                }
            }
        }

        let frecencySignals = (try? database.loadFrecencySignals(
            queryPrefix: query.lowercase,
            candidatePaths: Set(merged.keys)
        )) ?? [:]
        var missingLexicalPaths: [String] = []
        var prefixMissing: [(path: String, score: Double)] = []
        for (path, signal) in frecencySignals where merged[path]?.lexical == nil {
            if signal.exactPhraseScore > 0 {
                missingLexicalPaths.append(path)
            } else if signal.prefixPhraseScore > 0 {
                prefixMissing.append((path, signal.prefixPhraseScore))
            }
        }
        let prefixRecoveryCap = max(limit * 4, 100)
        if prefixMissing.count > prefixRecoveryCap {
            prefixMissing.sort { $0.score > $1.score }
            missingLexicalPaths.append(contentsOf: prefixMissing.prefix(prefixRecoveryCap).map(\.path))
        } else {
            missingLexicalPaths.append(contentsOf: prefixMissing.map(\.path))
        }
        for (path, item) in trigramIndex.items(forPaths: missingLexicalPaths) {
            if let kindFilter = query.kindFilter, item.kind != kindFilter { continue }
            let lexicalMatch = FuzzyMatcher.score(prepared: prepared, item: item)
            let signal = frecencySignals[path] ?? .zero
            if lexicalMatch != nil || (merged[path] == nil && signal.exactPhraseScore > 1e-4) {
                merged[path] = (item: item, lexical: lexicalMatch, semantic: merged[path]?.semantic)
            }
        }

        guard !merged.isEmpty else { return [] }

        let signals = merged.values.map { entry in
            let signal = frecencySignals[entry.item.path] ?? .zero
            return HybridRanker.CandidateSignals(
                item: entry.item,
                lexical: entry.lexical,
                semanticSimilarity: entry.semantic,
                frecency: signal.globalScore,
                frecencySignal: signal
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
