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
            let isHybridWordEmbedder = embedder.dimension == HybridWordEmbedder.totalDim
                && (embedder is HybridWordEmbedder || embedder.modelID.hasPrefix("hybrid-nlword-"))
            let queryHasSemanticBlock = isHybridWordEmbedder
                ? HybridWordEmbedder.hasSemanticSignal(in: queryVector)
                : true
            let oovSemanticThreshold = max(weights.semanticThreshold, 0.62)
            let effectiveSemanticThreshold = queryHasSemanticBlock
                ? weights.semanticThreshold
                : oovSemanticThreshold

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
                } else if hit.similarity >= effectiveSemanticThreshold {
                    if isHybridWordEmbedder {
                        if queryHasSemanticBlock {
                            guard Self.hasAlphabeticWordToken(item.name, minLength: 3) else {
                                continue
                            }
                        } else {
                            guard Self.sharesCharacterNgram(query: query.lowercase, name: item.lowercaseName) else {
                                continue
                            }
                        }
                    }
                    merged[item.path] = (item: item, lexical: nil, semantic: hit.similarity)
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

    private static func hasAlphabeticWordToken(_ text: String, minLength: Int) -> Bool {
        var run = 0
        for scalar in text.unicodeScalars {
            if scalar.properties.isAlphabetic {
                run += 1
                if run >= minLength {
                    return true
                }
            } else {
                run = 0
            }
        }
        return false
    }

    private static func sharesCharacterNgram(query: String, name: String) -> Bool {
        let terms = query.split(whereSeparator: \.isWhitespace)
        guard !terms.isEmpty else { return false }

        let nameBytes = Array(name.utf8)
        guard nameBytes.count >= 2 else { return false }

        let nameTrigrams = nameBytes.count >= 3 ? Set(PathTokenizer.trigrams(for: name)) : []

        @inline(__always)
        func foldASCII(_ byte: UInt8) -> UInt8 {
            (byte >= 0x41 && byte <= 0x5A) ? (byte | 0x20) : byte
        }

        for rawTerm in terms {
            let term = String(rawTerm)
            let termBytes = Array(term.utf8)
            if termBytes.count >= 3 {
                guard !nameTrigrams.isEmpty else { continue }
                for gram in PathTokenizer.trigrams(for: term) {
                    if nameTrigrams.contains(gram) {
                        return true
                    }
                }
            } else if termBytes.count == 2 {
                let g0 = foldASCII(termBytes[0])
                let g1 = foldASCII(termBytes[1])
                for i in 0...(nameBytes.count - 2) {
                    if foldASCII(nameBytes[i]) == g0 && foldASCII(nameBytes[i + 1]) == g1 {
                        return true
                    }
                }
            }
        }

        return false
    }
}
