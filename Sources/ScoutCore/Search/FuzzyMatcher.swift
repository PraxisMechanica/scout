import Foundation

/// Precision fuzzy matcher with optimal subsequence DP, highlight ranges,
/// multi-term ranking, and bounded Damerau-Levenshtein typo tolerance.
public enum FuzzyMatcher {
    public struct MatchResult: Sendable, Hashable {
        public let score: Double
        /// Strictly sorted, coalesced (non-overlapping, non-adjacent) half-open
        /// Character offsets `[lowerBound, upperBound)` strictly within `0...item.name.count`.
        public let matchedRanges: [MatchedRange]
        public let isExactOrPrefix: Bool

        public init(score: Double, matchedRanges: [MatchedRange], isExactOrPrefix: Bool) {
            self.score = score
            self.matchedRanges = matchedRanges
            self.isExactOrPrefix = isExactOrPrefix
        }
    }

    /// Pre-parsed query metadata reusable across all candidates in a single search pass.
    public struct PreparedQuery: Sendable {
        struct PreparedTerm: Sendable {
            let text: String
            let chars: [Character]
            let mask: UInt64
            let maskBitCount: Int
            let hasSlash: Bool
            let isASCII: Bool
            let bytes: [UInt8]
        }

        public let query: ParsedQuery
        let lowerQuery: String
        let hasSlash: Bool
        let isASCII: Bool
        let lowerQueryBytes: [UInt8]
        let terms: [PreparedTerm]
    }

    // MARK: - Scoring Constants

    private static let exactNameBonus: Double = 300.0
    private static let exactStemBonus: Double = 260.0
    private static let prefixBonus: Double = 180.0

    private static let dpBaseMatchScore: Double = 16.0
    private static let dpBoundaryBonus: Double = 32.0
    private static let dpConsecutiveBaseBonus: Double = 24.0
    private static let dpConsecutiveStepBonus: Double = 2.0
    private static let dpConsecutiveMaxSteps: Int = 8
    private static let dpGapPenalty: Double = -3.0
    private static let dpLeadingPenalty: Double = -1.0
    private static let dpNormalizedScale: Double = 400.0

    private static let pathMatchMultiplier: Double = 0.35
    private static let pathSubstringBonus: Double = 160.0
    private static let pathSuffixBonus: Double = 220.0

    private static let typoDist1BaseScore: Double = 140.0
    private static let typoDist2BaseScore: Double = 80.0
    private static let typoStemBonus: Double = 12.0
    private static let typoLeadingTokenBonus: Double = 8.0

    private static let allTermsInNameBonus: Double = 35.0
    private static let parentOnlyMatchPenalty: Double = 25.0
    private static let parentDepthPenaltyPerSegment: Double = 18.0
    private static let parentDepthMaxPenalty: Double = 90.0
    private static let maxNameCompactnessPenalty: Double = 40.0
    private static let nameCompactnessRate: Double = 0.6
    private static let maxPathCompactnessPenalty: Double = 15.0
    private static let pathCompactnessRate: Double = 0.05

    private static let minScore: Double = 1.0
    private static let maxScore: Double = 1000.0

    private static let maxDPChars: Int = 256
    private static let maxDPQueryChars: Int = 64
    private static let maxDPCells: Int = 16_384

    // MARK: - Internal Representation

    private struct TargetEntry {
        let char: Character
        /// Character index in the original `name` (or `path` for path targets).
        let sourceIndex: Int
        let isBoundary: Bool
    }

    private struct IndexedToken {
        let chars: [Character]
        let lowerBound: Int
        let upperBound: Int
    }

    private struct RawMatch {
        let score: Double
        let ranges: [MatchedRange]
        let isExactOrPrefix: Bool
        let matchedInName: Bool
    }

    // MARK: - Public API

    public static func prepare(_ query: ParsedQuery) -> PreparedQuery {
        let lowerQuery = normalizeConnectors(query.lowercase)
        let hasSlash = lowerQuery.contains("/")
        let isQueryASCII = isStrictASCII(lowerQuery)
        let lowerQueryBytes = isQueryASCII ? Array(lowerQuery.utf8) : []

        let rawTerms = lowerQuery.split(whereSeparator: \.isWhitespace)
        var terms: [PreparedQuery.PreparedTerm] = []
        terms.reserveCapacity(rawTerms.count)

        for rawTerm in rawTerms {
            let text = String(rawTerm)
            let isASCII = isStrictASCII(text)
            let bytes = isASCII ? Array(text.utf8) : []
            let mask = PathTokenizer.charMask(for: text)
            let chars = isASCII ? [] : Array(text)
            terms.append(
                PreparedQuery.PreparedTerm(
                    text: text,
                    chars: chars,
                    mask: mask,
                    maskBitCount: mask.nonzeroBitCount,
                    hasSlash: text.contains("/"),
                    isASCII: isASCII,
                    bytes: bytes
                )
            )
        }

        return PreparedQuery(
            query: query,
            lowerQuery: lowerQuery,
            hasSlash: hasSlash,
            isASCII: isQueryASCII,
            lowerQueryBytes: lowerQueryBytes,
            terms: terms
        )
    }

    public static func score(query: ParsedQuery, item: IndexedItem) -> MatchResult? {
        score(prepared: prepare(query), item: item)
    }

    public static func score(prepared: PreparedQuery, item: IndexedItem) -> MatchResult? {
        guard !prepared.lowerQuery.isEmpty, !prepared.terms.isEmpty else { return nil }

        if prepared.isASCII {
            switch tryScoreASCII(prepared: prepared, item: item) {
            case .matched(let result):
                return result
            case .noMatch:
                return nil
            case .fallbackUnicode:
                break
            }
        }

        return scoreUnicode(prepared: prepared, item: item)
    }

    // MARK: - ASCII UTF-8 Fast Path

    private enum ASCIIScoreOutcome {
        case matched(MatchResult)
        case noMatch
        case fallbackUnicode
    }

    private enum ASCIIPathOutcome {
        case matched(RawMatch)
        case noMatch
        case fallbackUnicode
    }

    private static func tryScoreASCII(prepared: PreparedQuery, item: IndexedItem) -> ASCIIScoreOutcome {
        let nameCheck: ASCIIScoreOutcome? = item.name.utf8.withContiguousStorageIfAvailable { nameBuf in
            guard isStrictASCII(nameBuf) else { return .fallbackUnicode }

            let nameLen = nameBuf.count
            let pathLen = item.lowercasePath.utf8.count
            let stemEndCount = asciiStemByteCount(nameBuf: nameBuf, ext: item.ext)
            let nameCharMask = asciiCharMask(nameBuf)

            let extContainsSlash = prepared.hasSlash
            var needFallbackToUnicode = false

            func scorePathFallback(term: PreparedQuery.PreparedTerm, isSlashQuery: Bool) -> RawMatch? {
                // Pre-filter before touching path bytes.
                if term.mask != 0 && (item.charMask & term.mask) != term.mask {
                    return nil
                }

                let pathOutcome: ASCIIPathOutcome? = item.path.utf8.withContiguousStorageIfAvailable { pathBuf in
                    guard isStrictASCII(pathBuf) else { return .fallbackUnicode }
                    let nameStart = asciiComputeNameStartInPath(pathBuf: pathBuf, nameBuf: nameBuf)
                    let result = term.bytes.withUnsafeBufferPointer { termBuf in
                        asciiScoreAgainstPath(
                            termBuf: termBuf,
                            pathBuf: pathBuf,
                            nameStartInPath: nameStart,
                            nameLen: nameLen,
                            isSlashQuery: isSlashQuery
                        )
                    }
                    if let result {
                        return .matched(result)
                    }
                    return .noMatch
                }

                switch pathOutcome {
                case .matched(let match):
                    return match
                case .noMatch:
                    return nil
                case .fallbackUnicode, nil:
                    needFallbackToUnicode = true
                    return nil
                }
            }

            // Single-term fast path.
            if prepared.terms.count == 1 {
                let term = prepared.terms[0]
                guard !term.bytes.isEmpty else { return .noMatch }

                let raw: RawMatch?
                if term.hasSlash {
                    raw = scorePathFallback(term: term, isSlashQuery: true)
                    if needFallbackToUnicode { return .fallbackUnicode }
                } else {
                    raw = term.bytes.withUnsafeBufferPointer { termBuf in
                        asciiScoreSingleNonSlashTerm(
                            termBuf: termBuf,
                            termMask: term.mask,
                            termMaskBitCount: term.maskBitCount,
                            nameBuf: nameBuf,
                            nameCharMask: nameCharMask,
                            stemEndCount: stemEndCount,
                            nameLen: nameLen,
                            pathLen: pathLen,
                            itemCharMask: item.charMask,
                            pathFallback: { scorePathFallback(term: term, isSlashQuery: false) }
                        )
                    }
                    if needFallbackToUnicode { return .fallbackUnicode }
                }

                guard let match = raw else { return .noMatch }
                return .matched(
                    MatchResult(
                        score: clampScore(match.score),
                        matchedRanges: coalesceRanges(match.ranges, maxCount: nameLen),
                        isExactOrPrefix: match.isExactOrPrefix
                    )
                )
            }

            // Multi-term ASCII path.
            var totalScore: Double = 0
            var nameMatchCount = 0
            var allRanges: [MatchedRange] = []

            for term in prepared.terms {
                guard !term.bytes.isEmpty else { continue }

                let termMatch: RawMatch?
                if term.hasSlash {
                    termMatch = scorePathFallback(term: term, isSlashQuery: true)
                    if needFallbackToUnicode { return .fallbackUnicode }
                } else {
                    termMatch = term.bytes.withUnsafeBufferPointer { termBuf in
                        asciiScoreSingleNonSlashTerm(
                            termBuf: termBuf,
                            termMask: term.mask,
                            termMaskBitCount: term.maskBitCount,
                            nameBuf: nameBuf,
                            nameCharMask: nameCharMask,
                            stemEndCount: stemEndCount,
                            nameLen: nameLen,
                            pathLen: pathLen,
                            itemCharMask: item.charMask,
                            pathFallback: { scorePathFallback(term: term, isSlashQuery: false) }
                        )
                    }
                    if needFallbackToUnicode { return .fallbackUnicode }
                }

                guard let match = termMatch else { return .noMatch }
                totalScore += match.score
                if match.matchedInName {
                    nameMatchCount += 1
                }
                allRanges.append(contentsOf: match.ranges)
            }

            var combinedScore = totalScore / Double(prepared.terms.count)
            if nameMatchCount == prepared.terms.count {
                combinedScore += allTermsInNameBonus
            } else if !extContainsSlash {
                let parentOnlyTerms = prepared.terms.count - nameMatchCount
                combinedScore -= Double(parentOnlyTerms) * parentOnlyMatchPenalty
            }

            var isExactOrPrefix = false
            if !extContainsSlash {
                let fullMatch = prepared.lowerQueryBytes.withUnsafeBufferPointer { fullBuf in
                    asciiScoreExactStemOrPrefix(
                        termBuf: fullBuf,
                        nameBuf: nameBuf,
                        stemEndCount: stemEndCount,
                        nameLen: nameLen,
                        pathLen: pathLen
                    )
                }
                if let fullMatch {
                    if fullMatch.score > combinedScore {
                        combinedScore = fullMatch.score
                        allRanges = fullMatch.ranges
                    } else {
                        allRanges.append(contentsOf: fullMatch.ranges)
                    }
                    isExactOrPrefix = fullMatch.isExactOrPrefix
                }
            }

            return .matched(
                MatchResult(
                    score: clampScore(combinedScore),
                    matchedRanges: coalesceRanges(allRanges, maxCount: nameLen),
                    isExactOrPrefix: isExactOrPrefix
                )
            )
        }

        return nameCheck ?? .fallbackUnicode
    }

    private static func asciiScoreSingleNonSlashTerm(
        termBuf: UnsafeBufferPointer<UInt8>,
        termMask: UInt64,
        termMaskBitCount: Int,
        nameBuf: UnsafeBufferPointer<UInt8>,
        nameCharMask: UInt64,
        stemEndCount: Int,
        nameLen: Int,
        pathLen: Int,
        itemCharMask: UInt64,
        pathFallback: () -> RawMatch?
    ) -> RawMatch? {
        // 1. Exact, stem, or prefix match on item.name.
        if let direct = asciiScoreExactStemOrPrefix(
            termBuf: termBuf,
            nameBuf: nameBuf,
            stemEndCount: stemEndCount,
            nameLen: nameLen,
            pathLen: pathLen
        ) {
            return direct
        }

        // 2. Optimal subsequence fuzzy DP on item.name (skipping DP when charMask or subsequence fails).
        if nameLen > 0
            && (termMask == 0 || (nameCharMask & termMask) == termMask)
            && asciiIsSubsequence(query: termBuf, of: nameBuf),
            let dpMatch = asciiFuzzyDP(query: termBuf, target: nameBuf)
        {
            let maxDP = maxPossibleDPScore(length: termBuf.count)
            let normalized = maxDP > 0 ? (dpMatch.score / maxDP) * dpNormalizedScale : 0
            let penalty = compactnessPenalty(
                nameLen: nameLen,
                queryLen: termBuf.count,
                pathLen: pathLen
            )
            let ranges = dpMatch.matchedIndices.map { MatchedRange(lowerBound: $0, upperBound: $0 + 1) }
            return RawMatch(
                score: clampScore(normalized - penalty),
                ranges: ranges,
                isExactOrPrefix: false,
                matchedInName: true
            )
        }

        // 3. Fallback: typo tolerance on item.name (for terms >= 4 bytes) with char-overlap pre-filter.
        var typoMatch: RawMatch?
        if termBuf.count >= 4 {
            let maxDistance = termBuf.count <= 6 ? 1 : 2
            let passesOverlap = termMask == 0
                || (nameCharMask & termMask).nonzeroBitCount + maxDistance >= termMaskBitCount
            if passesOverlap {
                typoMatch = asciiScoreTypoTolerance(
                    termBuf: termBuf,
                    nameBuf: nameBuf,
                    stemEndCount: stemEndCount,
                    nameLen: nameLen,
                    pathLen: pathLen,
                    maxDistance: maxDistance
                )
            }
        }

        // 4. Secondary substring match on item.path (pre-filtered by item.charMask).
        let pathMatch: RawMatch?
        if termMask == 0 || (itemCharMask & termMask) == termMask {
            pathMatch = pathFallback()
        } else {
            pathMatch = nil
        }

        switch (typoMatch, pathMatch) {
        case let (t?, p?):
            return t.score >= p.score ? t : p
        case let (t?, nil):
            return t
        case let (nil, p?):
            return p
        case (nil, nil):
            return nil
        }
    }

    private static func asciiScoreExactStemOrPrefix(
        termBuf: UnsafeBufferPointer<UInt8>,
        nameBuf: UnsafeBufferPointer<UInt8>,
        stemEndCount: Int,
        nameLen: Int,
        pathLen: Int
    ) -> RawMatch? {
        let m = termBuf.count
        guard m > 0, m <= nameLen else { return nil }

        for i in 0..<m {
            if foldASCII(nameBuf[i]) != termBuf[i] {
                return nil
            }
        }

        let isExactName = (m == nameLen)
        let isExactStem = !isExactName && stemEndCount > 0 && (m == stemEndCount)

        let bonus: Double
        let highlightEnd: Int
        if isExactName {
            bonus = exactNameBonus
            highlightEnd = nameLen
        } else if isExactStem {
            bonus = exactStemBonus
            highlightEnd = stemEndCount
        } else {
            bonus = prefixBonus
            highlightEnd = m
        }

        let penalty = compactnessPenalty(nameLen: nameLen, queryLen: m, pathLen: pathLen)
        let ranges = highlightEnd > 0
            ? [MatchedRange(lowerBound: 0, upperBound: min(highlightEnd, nameLen))]
            : []

        return RawMatch(
            score: clampScore(dpNormalizedScale + bonus - penalty),
            ranges: ranges,
            isExactOrPrefix: true,
            matchedInName: true
        )
    }

    private static func asciiScoreAgainstPath(
        termBuf: UnsafeBufferPointer<UInt8>,
        pathBuf: UnsafeBufferPointer<UInt8>,
        nameStartInPath: Int?,
        nameLen: Int,
        isSlashQuery: Bool
    ) -> RawMatch? {
        let m = termBuf.count
        let n = pathBuf.count
        guard m > 0, n > 0 else { return nil }

        let multiplier = isSlashQuery ? 1.0 : pathMatchMultiplier
        let pathPenalty = min(maxPathCompactnessPenalty, Double(n) * pathCompactnessRate)

        if let subStart = asciiFindBoundarySubstring(termBuf, in: pathBuf, requireBoundary: !isSlashQuery) {
            let subEnd = subStart + m
            let isSuffix = (subEnd == n)
            let isBoundaryStart = subStart == 0 || isASCIIBoundary(
                prev: pathBuf[subStart - 1],
                curr: pathBuf[subStart],
                next: (subStart + 1 < n) ? pathBuf[subStart + 1] : 0
            )

            var rawScore = dpNormalizedScale * 0.85
            if isSuffix && isSlashQuery {
                rawScore += pathSuffixBonus
            } else {
                rawScore += pathSubstringBonus
            }
            if isBoundaryStart {
                rawScore += 24.0
            }

            let mappedRanges = asciiMapPathRangeToName(
                startByte: subStart,
                endByte: subEnd,
                nameStartInPath: nameStartInPath,
                nameLen: nameLen
            )
            let matchedInName = !mappedRanges.isEmpty
            var depthPenalty: Double = 0
            if !isSlashQuery && !matchedInName {
                var segmentsAfter = 0
                for idx in subEnd..<n where pathBuf[idx] == 0x2F { // '/'
                    segmentsAfter += 1
                }
                depthPenalty = min(parentDepthMaxPenalty, Double(segmentsAfter) * parentDepthPenaltyPerSegment)
            }
            let finalScore = clampScore(rawScore * multiplier - pathPenalty - depthPenalty)
            return RawMatch(
                score: finalScore,
                ranges: mappedRanges,
                isExactOrPrefix: isSlashQuery && isSuffix,
                matchedInName: matchedInName
            )
        }

        guard isSlashQuery,
              asciiIsSubsequence(query: termBuf, of: pathBuf),
              let dpMatch = asciiFuzzyDP(query: termBuf, target: pathBuf)
        else {
            return nil
        }

        let maxDP = maxPossibleDPScore(length: m)
        let normalized = maxDP > 0 ? (dpMatch.score / maxDP) * dpNormalizedScale : 0
        guard normalized > 0 else { return nil }

        var mappedRanges: [MatchedRange] = []
        if let nameStart = nameStartInPath {
            for idx in dpMatch.matchedIndices where idx >= nameStart {
                let local = idx - nameStart
                if local >= 0 && local < nameLen {
                    mappedRanges.append(MatchedRange(lowerBound: local, upperBound: local + 1))
                }
            }
        }

        return RawMatch(
            score: clampScore(normalized - pathPenalty),
            ranges: mappedRanges,
            isExactOrPrefix: false,
            matchedInName: !mappedRanges.isEmpty
        )
    }

    private static func asciiIsSubsequence(
        query: UnsafeBufferPointer<UInt8>,
        of target: UnsafeBufferPointer<UInt8>
    ) -> Bool {
        let qCount = query.count
        guard qCount > 0, qCount <= target.count else { return false }
        var qi = 0
        for byte in target {
            if foldASCII(byte) == query[qi] {
                qi += 1
                if qi == qCount {
                    return true
                }
            }
        }
        return false
    }

    private static func asciiFuzzyDP(
        query: UnsafeBufferPointer<UInt8>,
        target: UnsafeBufferPointer<UInt8>
    ) -> DPResult? {
        let m = query.count
        let n = target.count
        guard m > 0, m <= n else { return nil }

        if m > maxDPQueryChars || n > maxDPChars || m * n > maxDPCells {
            return asciiGreedyBoundarySubsequence(query: query, target: target)
        }

        let negInf = -Double.infinity
        let total = m * n
        var matchScores = [Double](repeating: negInf, count: total)
        var streaks = [Int](repeating: 0, count: total)
        var parents = [Int](repeating: -1, count: total)

        @inline(__always)
        func boundaryAt(_ j: Int) -> Double {
            if j == 0 { return dpBoundaryBonus }
            let next: UInt8 = (j + 1 < n) ? target[j + 1] : 0
            return isASCIIBoundary(prev: target[j - 1], curr: target[j], next: next)
                ? dpBoundaryBonus
                : 0.0
        }

        let q0 = query[0]
        for j in 0..<n where foldASCII(target[j]) == q0 {
            let leading = dpLeadingPenalty * Double(j)
            matchScores[j] = dpBaseMatchScore + boundaryAt(j) + leading
            streaks[j] = 1
        }

        for i in 1..<m {
            let qi = query[i]
            let prevRow = (i - 1) * n
            let currRow = i * n

            var bestGapScore = negInf
            var bestGapIdx = -1

            for j in i..<n {
                if j >= 2 {
                    if bestGapScore.isFinite {
                        bestGapScore += dpGapPenalty
                    }
                    let k = j - 2
                    let prevScore = matchScores[prevRow + k]
                    if prevScore.isFinite {
                        let cand = prevScore + dpGapPenalty
                        if cand > bestGapScore {
                            bestGapScore = cand
                            bestGapIdx = k
                        }
                    }
                }

                guard foldASCII(target[j]) == qi else { continue }

                let boundaryBonus = boundaryAt(j)
                var bestScore = negInf
                var bestPrev = -1
                var bestStreak = 1

                if bestGapScore.isFinite {
                    bestScore = bestGapScore + dpBaseMatchScore + boundaryBonus
                    bestPrev = bestGapIdx
                    bestStreak = 1
                }

                let consecPrevScore = matchScores[prevRow + j - 1]
                if consecPrevScore.isFinite {
                    let newStreak = streaks[prevRow + j - 1] + 1
                    let bonus = consecutiveBonus(forStreak: newStreak)
                    let consecCand = consecPrevScore + dpBaseMatchScore + bonus
                    if consecCand >= bestScore {
                        bestScore = consecCand
                        bestPrev = j - 1
                        bestStreak = newStreak
                    }
                }

                if bestScore.isFinite {
                    matchScores[currRow + j] = bestScore
                    streaks[currRow + j] = bestStreak
                    parents[currRow + j] = bestPrev
                }
            }
        }

        let lastRow = (m - 1) * n
        var bestEndScore = negInf
        var bestEndIdx = -1
        for j in (m - 1)..<n {
            let s = matchScores[lastRow + j]
            if s > bestEndScore {
                bestEndScore = s
                bestEndIdx = j
            }
        }

        guard bestEndIdx >= 0, bestEndScore.isFinite else { return nil }

        var matched = [Int](repeating: 0, count: m)
        var cursor = bestEndIdx
        for i in stride(from: m - 1, through: 0, by: -1) {
            matched[i] = cursor
            cursor = parents[i * n + cursor]
        }

        return DPResult(score: bestEndScore, matchedIndices: matched)
    }

    private static func asciiGreedyBoundarySubsequence(
        query: UnsafeBufferPointer<UInt8>,
        target: UnsafeBufferPointer<UInt8>
    ) -> DPResult? {
        let m = query.count
        let n = target.count
        var matched: [Int] = []
        matched.reserveCapacity(m)
        var startIdx = 0
        var totalScore: Double = 0
        var prevIdx = -1
        var streak = 0

        @inline(__always)
        func isBoundaryAt(_ j: Int) -> Bool {
            if j == 0 { return true }
            let next: UInt8 = (j + 1 < n) ? target[j + 1] : 0
            return isASCIIBoundary(prev: target[j - 1], curr: target[j], next: next)
        }

        for i in 0..<m {
            let qi = query[i]
            let limit = n - (m - i - 1)
            var chosen = -1

            for j in startIdx..<limit where foldASCII(target[j]) == qi {
                if chosen == -1 {
                    chosen = j
                }
                if isBoundaryAt(j) {
                    chosen = j
                    break
                }
            }

            guard chosen >= 0 else { return nil }
            matched.append(chosen)

            if prevIdx == -1 {
                totalScore += dpBaseMatchScore
                    + (isBoundaryAt(chosen) ? dpBoundaryBonus : 0.0)
                    + dpLeadingPenalty * Double(chosen)
                streak = 1
            } else if chosen == prevIdx + 1 {
                streak += 1
                totalScore += dpBaseMatchScore + consecutiveBonus(forStreak: streak)
            } else {
                let skipped = chosen - prevIdx - 1
                streak = 1
                totalScore += dpBaseMatchScore
                    + (isBoundaryAt(chosen) ? dpBoundaryBonus : 0.0)
                    + dpGapPenalty * Double(skipped)
            }

            prevIdx = chosen
            startIdx = chosen + 1
        }

        return DPResult(score: totalScore, matchedIndices: matched)
    }

    private static func asciiScoreTypoTolerance(
        termBuf: UnsafeBufferPointer<UInt8>,
        nameBuf: UnsafeBufferPointer<UInt8>,
        stemEndCount: Int,
        nameLen: Int,
        pathLen: Int,
        maxDistance: Int
    ) -> RawMatch? {
        let qLen = termBuf.count
        var bestScore: Double = -Double.infinity
        var bestRange: MatchedRange?

        func considerCandidate(distance: Int, range: MatchedRange, isFullStem: Bool) {
            let base = distance == 1 ? typoDist1BaseScore : typoDist2BaseScore
            var candidateScore = base
            if isFullStem {
                candidateScore += typoStemBonus
            } else if range.lowerBound == 0 {
                candidateScore += typoLeadingTokenBonus
            }
            candidateScore -= compactnessPenalty(
                nameLen: nameLen,
                queryLen: qLen,
                pathLen: pathLen
            ) * 0.5

            if candidateScore > bestScore {
                bestScore = candidateScore
                bestRange = range
            }
        }

        // Check full filename stem first.
        if stemEndCount > 0 && abs(qLen - stemEndCount) <= maxDistance {
            if let dist = asciiBoundedDamerauLevenshtein(
                termBuf,
                nameBuf,
                targetStart: 0,
                targetEnd: stemEndCount,
                maxDistance: maxDistance
            ) {
                considerCandidate(
                    distance: dist,
                    range: MatchedRange(lowerBound: 0, upperBound: min(stemEndCount, nameLen)),
                    isFullStem: true
                )
            }
        }

        // Check individual filename tokens matching PathTokenizer rules without allocating.
        var tokenStart: Int?

        func evaluateToken(start: Int, end: Int) {
            let len = end - start
            guard len > 0, abs(qLen - len) <= maxDistance else { return }
            if let dist = asciiBoundedDamerauLevenshtein(
                termBuf,
                nameBuf,
                targetStart: start,
                targetEnd: end,
                maxDistance: maxDistance
            ) {
                considerCandidate(
                    distance: dist,
                    range: MatchedRange(lowerBound: start, upperBound: end),
                    isFullStem: false
                )
            }
        }

        for i in 0..<nameLen {
            let curr = nameBuf[i]
            let isLetter = isASCIIAlpha(curr)
            let isNumber = isASCIIDigit(curr)

            guard isLetter || isNumber else {
                if let start = tokenStart {
                    evaluateToken(start: start, end: i)
                    tokenStart = nil
                }
                continue
            }

            guard tokenStart != nil else {
                tokenStart = i
                continue
            }

            let prev = nameBuf[i - 1]
            let next: UInt8 = (i + 1 < nameLen) ? nameBuf[i + 1] : 0

            let shouldSplit =
                (isASCIIAlpha(prev) && isNumber)
                || (isASCIIDigit(prev) && isLetter)
                || (isASCIILower(prev) && isASCIIUpper(curr))
                || (isASCIIUpper(prev) && isASCIIUpper(curr) && isASCIILower(next))

            if shouldSplit {
                if let start = tokenStart {
                    evaluateToken(start: start, end: i)
                }
                tokenStart = i
            }
        }

        if let start = tokenStart {
            evaluateToken(start: start, end: nameLen)
        }

        guard let range = bestRange else { return nil }
        return RawMatch(
            score: clampScore(bestScore),
            ranges: [range],
            isExactOrPrefix: false,
            matchedInName: true
        )
    }

    private static func asciiBoundedDamerauLevenshtein(
        _ a: UnsafeBufferPointer<UInt8>,
        _ target: UnsafeBufferPointer<UInt8>,
        targetStart: Int,
        targetEnd: Int,
        maxDistance: Int
    ) -> Int? {
        let m = a.count
        let n = targetEnd - targetStart
        if abs(m - n) > maxDistance { return nil }
        if m == 0 { return n <= maxDistance ? n : nil }
        if n == 0 { return m <= maxDistance ? m : nil }

        let inf = maxDistance + 1
        let width = n + 1
        var prevPrev = [Int](repeating: 0, count: width)
        var prev = Array(0...n)
        var curr = [Int](repeating: inf, count: width)

        for i in 1...m {
            curr[0] = i
            var rowMin = curr[0]
            let ai = a[i - 1]
            let prevAi: UInt8 = i > 1 ? a[i - 2] : 0

            for j in 1...n {
                let bj = foldASCII(target[targetStart + j - 1])
                let cost = (ai == bj) ? 0 : 1

                var best = min(
                    prev[j] + 1,
                    curr[j - 1] + 1,
                    prev[j - 1] + cost
                )

                if i > 1 && j > 1 {
                    let prevBj = foldASCII(target[targetStart + j - 2])
                    if ai == prevBj && prevAi == bj {
                        best = min(best, prevPrev[j - 2] + 1)
                    }
                }

                curr[j] = best
                if best < rowMin {
                    rowMin = best
                }
            }

            if rowMin > maxDistance {
                return nil
            }

            swap(&prevPrev, &prev)
            swap(&prev, &curr)
        }

        let result = prev[n]
        return result <= maxDistance ? result : nil
    }

    // MARK: - ASCII Byte Helpers

    @inline(__always)
    private static func isStrictASCII(_ string: String) -> Bool {
        string.utf8.withContiguousStorageIfAvailable { isStrictASCII($0) }
            ?? string.utf8.allSatisfy { $0 < 0x80 && $0 != 0x0D }
    }

    @inline(__always)
    private static func isStrictASCII(_ buffer: UnsafeBufferPointer<UInt8>) -> Bool {
        for byte in buffer {
            // Exclude non-ASCII and '\r' so UTF-8 byte offsets equal Character offsets strictly.
            if byte >= 0x80 || byte == 0x0D {
                return false
            }
        }
        return true
    }

    @inline(__always)
    private static func foldASCII(_ byte: UInt8) -> UInt8 {
        (byte >= 0x41 && byte <= 0x5A) ? (byte | 0x20) : byte
    }

    @inline(__always)
    private static func isASCIIAlpha(_ b: UInt8) -> Bool {
        (b >= 0x61 && b <= 0x7A) || (b >= 0x41 && b <= 0x5A)
    }

    @inline(__always)
    private static func isASCIIUpper(_ b: UInt8) -> Bool {
        b >= 0x41 && b <= 0x5A
    }

    @inline(__always)
    private static func isASCIILower(_ b: UInt8) -> Bool {
        b >= 0x61 && b <= 0x7A
    }

    @inline(__always)
    private static func isASCIIDigit(_ b: UInt8) -> Bool {
        b >= 0x30 && b <= 0x39
    }

    @inline(__always)
    private static func isASCIIAlnum(_ b: UInt8) -> Bool {
        isASCIIAlpha(b) || isASCIIDigit(b)
    }

    @inline(__always)
    private static func isASCIIBoundary(prev: UInt8, curr: UInt8, next: UInt8) -> Bool {
        if !isASCIIAlnum(prev) {
            return true
        }
        if isASCIILower(prev) && isASCIIUpper(curr) {
            return true
        }
        if (isASCIIAlpha(prev) && isASCIIDigit(curr)) || (isASCIIDigit(prev) && isASCIIAlpha(curr)) {
            return true
        }
        if isASCIIUpper(prev) && isASCIIUpper(curr) && isASCIILower(next) {
            return true
        }
        return false
    }

    private static func asciiCharMask(_ buffer: UnsafeBufferPointer<UInt8>) -> UInt64 {
        var mask: UInt64 = 0
        for byte in buffer {
            if byte >= 0x61 && byte <= 0x7A {
                mask |= UInt64(1) << UInt64(byte - 0x61)
            } else if byte >= 0x41 && byte <= 0x5A {
                mask |= UInt64(1) << UInt64(byte - 0x41)
            } else if byte >= 0x30 && byte <= 0x39 {
                mask |= UInt64(1) << UInt64(26 + (byte - 0x30))
            } else {
                switch byte {
                case 0x5F: // '_'
                    mask |= UInt64(1) << 36
                case 0x2D: // '-'
                    mask |= UInt64(1) << 37
                case 0x2E: // '.'
                    mask |= UInt64(1) << 38
                case 0x2F: // '/'
                    mask |= UInt64(1) << 39
                default:
                    break
                }
            }
        }
        return mask
    }

    private static func asciiStemByteCount(
        nameBuf: UnsafeBufferPointer<UInt8>,
        ext: String
    ) -> Int {
        guard !ext.isEmpty else { return nameBuf.count }
        let extCount = ext.utf8.count
        let suffixLen = extCount + 1
        guard nameBuf.count > suffixLen else { return nameBuf.count }

        let start = nameBuf.count - suffixLen
        guard nameBuf[start] == 0x2E else { return nameBuf.count } // '.'

        var idx = start + 1
        for extByte in ext.utf8 {
            if foldASCII(nameBuf[idx]) != foldASCII(extByte) {
                return nameBuf.count
            }
            idx += 1
        }
        return start
    }

    private static func asciiFindBoundarySubstring(
        _ needle: UnsafeBufferPointer<UInt8>,
        in haystack: UnsafeBufferPointer<UInt8>,
        requireBoundary: Bool
    ) -> Int? {
        let m = needle.count
        let n = haystack.count
        guard m > 0, m <= n else { return nil }
        let lastStart = n - m
        let first = needle[0]
        var firstAnyMatch: Int?

        for start in 0...lastStart where foldASCII(haystack[start]) == first {
            var matched = true
            for offset in 1..<m where foldASCII(haystack[start + offset]) != needle[offset] {
                matched = false
                break
            }
            if matched {
                let isBoundary = start == 0 || isASCIIBoundary(
                    prev: haystack[start - 1],
                    curr: haystack[start],
                    next: (start + 1 < n) ? haystack[start + 1] : 0
                )
                if isBoundary {
                    return start
                }
                if !requireBoundary && firstAnyMatch == nil {
                    firstAnyMatch = start
                }
            }
        }
        return firstAnyMatch
    }

    private static func asciiComputeNameStartInPath(
        pathBuf: UnsafeBufferPointer<UInt8>,
        nameBuf: UnsafeBufferPointer<UInt8>
    ) -> Int? {
        let nameCount = nameBuf.count
        guard nameCount > 0, pathBuf.count >= nameCount else { return nil }
        var pCount = pathBuf.count
        while pCount > 1 && pathBuf[pCount - 1] == 0x2F { // '/'
            pCount -= 1
        }
        guard pCount >= nameCount else { return nil }
        let start = pCount - nameCount
        for i in 0..<nameCount {
            if pathBuf[start + i] != nameBuf[i] {
                return nil
            }
        }
        return start
    }

    private static func asciiMapPathRangeToName(
        startByte: Int,
        endByte: Int,
        nameStartInPath: Int?,
        nameLen: Int
    ) -> [MatchedRange] {
        guard let nameStart = nameStartInPath, nameLen > 0 else { return [] }
        let localStart = max(0, startByte - nameStart)
        let localEnd = min(nameLen, endByte - nameStart)
        guard localStart < localEnd else { return [] }
        return [MatchedRange(lowerBound: localStart, upperBound: localEnd)]
    }

    // MARK: - Unicode Fallback Path

    private static func scoreUnicode(prepared: PreparedQuery, item: IndexedItem) -> MatchResult? {
        let nameChars = Array(item.name)
        let nameEntries = buildEntries(from: nameChars)
        let stemEndCount = stemCharacterCount(nameChars: nameChars, ext: item.ext)
        let stemEntries = buildStemEntries(from: nameEntries, stemEndCount: stemEndCount)
        let nameLen = nameChars.count
        let pathLen = item.lowercasePath.utf8.count
        let normalizedLowerName = normalizeConnectors(item.lowercaseName)
        let nameCharMask = PathTokenizer.charMask(for: normalizedLowerName)
        let normalizedLowerPath = normalizeConnectors(item.lowercasePath)
        let effectiveItemCharMask: UInt64
        if normalizedLowerPath != item.lowercasePath {
            effectiveItemCharMask = item.charMask | PathTokenizer.charMask(for: normalizedLowerPath)
        } else if normalizedLowerName != item.lowercaseName {
            effectiveItemCharMask = item.charMask | nameCharMask
        } else {
            effectiveItemCharMask = item.charMask
        }

        // Lazily materialize path data only if needed.
        var cachedPathChars: [Character]?
        var cachedPathEntries: [TargetEntry]?
        var cachedNameStartInPath: Int?

        func getPathData() -> (chars: [Character], entries: [TargetEntry], nameStartInPath: Int?) {
            if let chars = cachedPathChars, let entries = cachedPathEntries {
                return (chars, entries, cachedNameStartInPath)
            }
            let rawPathChars = Array(item.path)
            let entries = buildEntries(from: rawPathChars)
            let nameStart = computeNameStartInPath(pathChars: rawPathChars, nameChars: nameChars)
            cachedPathChars = rawPathChars
            cachedPathEntries = entries
            cachedNameStartInPath = nameStart
            return (rawPathChars, entries, nameStart)
        }

        // Single-term fast path.
        if prepared.terms.count == 1 {
            let term = prepared.terms[0]
            let termChars = term.chars.isEmpty ? Array(term.text) : term.chars
            guard !termChars.isEmpty else { return nil }

            let raw: RawMatch?
            if term.hasSlash {
                if term.mask != 0 && (effectiveItemCharMask & term.mask) != term.mask {
                    return nil
                }
                let pathData = getPathData()
                raw = scoreAgainstPath(
                    termChars: termChars,
                    pathEntries: pathData.entries,
                    pathCharCount: pathData.chars.count,
                    nameStartInPath: pathData.nameStartInPath,
                    nameLen: nameLen,
                    isSlashQuery: true
                )
            } else {
                raw = scoreSingleNonSlashTerm(
                    termChars: termChars,
                    termMask: term.mask,
                    termMaskBitCount: term.maskBitCount,
                    nameChars: nameChars,
                    nameEntries: nameEntries,
                    nameCharMask: nameCharMask,
                    stemEntries: stemEntries,
                    stemEndCount: stemEndCount,
                    nameLen: nameLen,
                    pathLen: pathLen,
                    itemCharMask: effectiveItemCharMask,
                    getPathData: getPathData
                )
            }

            guard let match = raw else { return nil }
            let finalScore = clampScore(match.score)
            let ranges = coalesceRanges(match.ranges, maxCount: nameLen)
            return MatchResult(
                score: finalScore,
                matchedRanges: ranges,
                isExactOrPrefix: match.isExactOrPrefix
            )
        }

        // Multi-term query: every term must match in name or path.
        var totalScore: Double = 0
        var nameMatchCount = 0
        var allRanges: [MatchedRange] = []

        for term in prepared.terms {
            let termChars = term.chars.isEmpty ? Array(term.text) : term.chars
            guard !termChars.isEmpty else { continue }

            let termMatch: RawMatch?
            if term.hasSlash {
                if term.mask != 0 && (effectiveItemCharMask & term.mask) != term.mask {
                    return nil
                }
                let pathData = getPathData()
                termMatch = scoreAgainstPath(
                    termChars: termChars,
                    pathEntries: pathData.entries,
                    pathCharCount: pathData.chars.count,
                    nameStartInPath: pathData.nameStartInPath,
                    nameLen: nameLen,
                    isSlashQuery: true
                )
            } else {
                termMatch = scoreSingleNonSlashTerm(
                    termChars: termChars,
                    termMask: term.mask,
                    termMaskBitCount: term.maskBitCount,
                    nameChars: nameChars,
                    nameEntries: nameEntries,
                    nameCharMask: nameCharMask,
                    stemEntries: stemEntries,
                    stemEndCount: stemEndCount,
                    nameLen: nameLen,
                    pathLen: pathLen,
                    itemCharMask: effectiveItemCharMask,
                    getPathData: getPathData
                )
            }

            guard let match = termMatch else { return nil }
            totalScore += match.score
            if match.matchedInName {
                nameMatchCount += 1
            }
            allRanges.append(contentsOf: match.ranges)
        }

        var combinedScore = totalScore / Double(prepared.terms.count)
        if nameMatchCount == prepared.terms.count {
            combinedScore += allTermsInNameBonus
        } else if !prepared.hasSlash {
            let parentOnlyTerms = prepared.terms.count - nameMatchCount
            combinedScore -= Double(parentOnlyTerms) * parentOnlyMatchPenalty
        }

        var isExactOrPrefix = false

        // Bonus if the full multi-word query is an exact/stem/prefix match on item.name.
        if !prepared.hasSlash {
            let fullChars = Array(prepared.lowerQuery)
            if let fullMatch = scoreExactStemOrPrefix(
                termChars: fullChars,
                nameEntries: nameEntries,
                stemEntries: stemEntries,
                stemEndCount: stemEndCount,
                nameLen: nameLen,
                pathLen: pathLen
            ) {
                if fullMatch.score > combinedScore {
                    combinedScore = fullMatch.score
                    allRanges = fullMatch.ranges
                } else {
                    allRanges.append(contentsOf: fullMatch.ranges)
                }
                isExactOrPrefix = fullMatch.isExactOrPrefix
            }
        }

        return MatchResult(
            score: clampScore(combinedScore),
            matchedRanges: coalesceRanges(allRanges, maxCount: nameLen),
            isExactOrPrefix: isExactOrPrefix
        )
    }

    // MARK: - Single-Term Scoring (Unicode)

    private static func scoreSingleNonSlashTerm(
        termChars: [Character],
        termMask: UInt64,
        termMaskBitCount: Int,
        nameChars: [Character],
        nameEntries: [TargetEntry],
        nameCharMask: UInt64,
        stemEntries: [TargetEntry],
        stemEndCount: Int,
        nameLen: Int,
        pathLen: Int,
        itemCharMask: UInt64,
        getPathData: () -> (chars: [Character], entries: [TargetEntry], nameStartInPath: Int?)
    ) -> RawMatch? {
        // 1. Exact, stem, or prefix match on item.name.
        if let direct = scoreExactStemOrPrefix(
            termChars: termChars,
            nameEntries: nameEntries,
            stemEntries: stemEntries,
            stemEndCount: stemEndCount,
            nameLen: nameLen,
            pathLen: pathLen
        ) {
            return direct
        }

        // 2. Optimal subsequence fuzzy DP on item.name.
        if !nameEntries.isEmpty,
           (termMask == 0 || (nameCharMask & termMask) == termMask),
           let dpMatch = fuzzyDP(query: termChars, target: nameEntries)
        {
            let maxDP = maxPossibleDPScore(length: termChars.count)
            let normalized = maxDP > 0 ? (dpMatch.score / maxDP) * dpNormalizedScale : 0
            let penalty = compactnessPenalty(
                nameLen: nameLen,
                queryLen: termChars.count,
                pathLen: pathLen
            )
            let ranges = dpMatch.matchedIndices.map { idx -> MatchedRange in
                let src = nameEntries[idx].sourceIndex
                return MatchedRange(lowerBound: src, upperBound: src + 1)
            }
            return RawMatch(
                score: clampScore(normalized - penalty),
                ranges: ranges,
                isExactOrPrefix: false,
                matchedInName: true
            )
        }

        // 3. Fallback: typo tolerance on item.name (for terms >= 4 chars) with char-overlap pre-filter.
        var typoMatch: RawMatch?
        if termChars.count >= 4 {
            let maxDistance = termChars.count <= 6 ? 1 : 2
            let passesOverlap = termMask == 0
                || (nameCharMask & termMask).nonzeroBitCount + maxDistance >= termMaskBitCount
            if passesOverlap {
                typoMatch = scoreTypoTolerance(
                    termChars: termChars,
                    nameChars: nameChars,
                    stemEntries: stemEntries,
                    stemEndCount: stemEndCount,
                    nameLen: nameLen,
                    pathLen: pathLen
                )
            }
        }

        // 4. Secondary substring/tight match on item.path (pre-filtered by item.charMask).
        let pathMatch: RawMatch?
        if termMask == 0 || (itemCharMask & termMask) == termMask {
            let pathData = getPathData()
            pathMatch = scoreAgainstPath(
                termChars: termChars,
                pathEntries: pathData.entries,
                pathCharCount: pathData.chars.count,
                nameStartInPath: pathData.nameStartInPath,
                nameLen: nameLen,
                isSlashQuery: false
            )
        } else {
            pathMatch = nil
        }

        switch (typoMatch, pathMatch) {
        case let (t?, p?):
            return t.score >= p.score ? t : p
        case let (t?, nil):
            return t
        case let (nil, p?):
            return p
        case (nil, nil):
            return nil
        }
    }

    private static func scoreExactStemOrPrefix(
        termChars: [Character],
        nameEntries: [TargetEntry],
        stemEntries: [TargetEntry],
        stemEndCount: Int,
        nameLen: Int,
        pathLen: Int
    ) -> RawMatch? {
        guard !termChars.isEmpty, termChars.count <= nameEntries.count else { return nil }

        let matchesPrefix = entriesStartWith(nameEntries, prefix: termChars)
        guard matchesPrefix else { return nil }

        let isExactName = (termChars.count == nameEntries.count)
        let isExactStem = !isExactName
            && !stemEntries.isEmpty
            && (termChars.count == stemEntries.count)
            && entriesStartWith(stemEntries, prefix: termChars)

        let bonus: Double
        let highlightEnd: Int
        if isExactName {
            bonus = exactNameBonus
            highlightEnd = nameLen
        } else if isExactStem {
            bonus = exactStemBonus
            highlightEnd = stemEndCount
        } else {
            bonus = prefixBonus
            let lastMatchedIdx = termChars.count - 1
            highlightEnd = nameEntries[lastMatchedIdx].sourceIndex + 1
        }

        let penalty = compactnessPenalty(
            nameLen: nameLen,
            queryLen: termChars.count,
            pathLen: pathLen
        )

        let ranges = highlightEnd > 0
            ? [MatchedRange(lowerBound: 0, upperBound: min(highlightEnd, nameLen))]
            : []

        return RawMatch(
            score: clampScore(dpNormalizedScale + bonus - penalty),
            ranges: ranges,
            isExactOrPrefix: true,
            matchedInName: true
        )
    }

    private static func scoreAgainstPath(
        termChars: [Character],
        pathEntries: [TargetEntry],
        pathCharCount: Int,
        nameStartInPath: Int?,
        nameLen: Int,
        isSlashQuery: Bool
    ) -> RawMatch? {
        guard !termChars.isEmpty, !pathEntries.isEmpty else { return nil }

        let multiplier = isSlashQuery ? 1.0 : pathMatchMultiplier
        let pathPenalty = min(maxPathCompactnessPenalty, Double(pathCharCount) * pathCompactnessRate)

        if let subStart = findBoundarySubstring(termChars, in: pathEntries, requireBoundary: !isSlashQuery) {
            let subEnd = subStart + termChars.count
            let isSuffix = (subEnd == pathCharCount)
            let isBoundaryStart = pathEntries[subStart].isBoundary

            var rawScore = dpNormalizedScale * 0.85
            if isSuffix && isSlashQuery {
                rawScore += pathSuffixBonus
            } else {
                rawScore += pathSubstringBonus
            }
            if isBoundaryStart {
                rawScore += 24.0
            }

            let mappedRanges = mapPathIndicesToNameRanges(
                startEntry: subStart,
                endEntry: subEnd,
                pathEntries: pathEntries,
                nameStartInPath: nameStartInPath,
                nameLen: nameLen
            )
            let matchedInName = !mappedRanges.isEmpty
            var depthPenalty: Double = 0
            if !isSlashQuery && !matchedInName {
                var segmentsAfter = 0
                for idx in subEnd..<pathEntries.count where pathEntries[idx].char == "/" {
                    segmentsAfter += 1
                }
                depthPenalty = min(parentDepthMaxPenalty, Double(segmentsAfter) * parentDepthPenaltyPerSegment)
            }
            let finalScore = clampScore(rawScore * multiplier - pathPenalty - depthPenalty)
            return RawMatch(
                score: finalScore,
                ranges: mappedRanges,
                isExactOrPrefix: isSlashQuery && isSuffix,
                matchedInName: matchedInName
            )
        }

        guard isSlashQuery, let dpMatch = fuzzyDP(query: termChars, target: pathEntries) else {
            return nil
        }

        let maxDP = maxPossibleDPScore(length: termChars.count)
        let normalized = maxDP > 0 ? (dpMatch.score / maxDP) * dpNormalizedScale : 0
        guard normalized > 0 else { return nil }

        var mappedRanges: [MatchedRange] = []
        if let nameStart = nameStartInPath {
            for entryIdx in dpMatch.matchedIndices {
                let src = pathEntries[entryIdx].sourceIndex
                if src >= nameStart {
                    let local = src - nameStart
                    if local >= 0 && local < nameLen {
                        mappedRanges.append(MatchedRange(lowerBound: local, upperBound: local + 1))
                    }
                }
            }
        }

        return RawMatch(
            score: clampScore(normalized - pathPenalty),
            ranges: mappedRanges,
            isExactOrPrefix: false,
            matchedInName: !mappedRanges.isEmpty
        )
    }

    // MARK: - Optimal Subsequence Fuzzy DP (fzy/nucleo-style)

    private struct DPResult {
        let score: Double
        let matchedIndices: [Int]
    }

    private static func isSubsequence(_ query: [Character], of target: [TargetEntry]) -> Bool {
        var qi = 0
        let qCount = query.count
        for entry in target {
            if entry.char == query[qi] {
                qi += 1
                if qi == qCount {
                    return true
                }
            }
        }
        return false
    }

    private static func fuzzyDP(query: [Character], target: [TargetEntry]) -> DPResult? {
        let m = query.count
        let n = target.count
        guard m > 0, m <= n else { return nil }
        guard isSubsequence(query, of: target) else { return nil }

        if m > maxDPQueryChars || n > maxDPChars || m * n > maxDPCells {
            return greedyBoundarySubsequence(query: query, target: target)
        }

        let negInf = -Double.infinity
        let total = m * n
        var matchScores = [Double](repeating: negInf, count: total)
        var streaks = [Int](repeating: 0, count: total)
        var parents = [Int](repeating: -1, count: total)

        let q0 = query[0]
        for j in 0..<n where target[j].char == q0 {
            let boundary = target[j].isBoundary ? dpBoundaryBonus : 0.0
            let leading = dpLeadingPenalty * Double(j)
            matchScores[j] = dpBaseMatchScore + boundary + leading
            streaks[j] = 1
        }

        for i in 1..<m {
            let qi = query[i]
            let prevRow = (i - 1) * n
            let currRow = i * n

            var bestGapScore = negInf
            var bestGapIdx = -1

            for j in i..<n {
                if j >= 2 {
                    if bestGapScore.isFinite {
                        bestGapScore += dpGapPenalty
                    }
                    let k = j - 2
                    let prevScore = matchScores[prevRow + k]
                    if prevScore.isFinite {
                        let cand = prevScore + dpGapPenalty
                        if cand > bestGapScore {
                            bestGapScore = cand
                            bestGapIdx = k
                        }
                    }
                }

                guard target[j].char == qi else { continue }

                let boundaryBonus = target[j].isBoundary ? dpBoundaryBonus : 0.0
                var bestScore = negInf
                var bestPrev = -1
                var bestStreak = 1

                if bestGapScore.isFinite {
                    let gapCand = bestGapScore + dpBaseMatchScore + boundaryBonus
                    bestScore = gapCand
                    bestPrev = bestGapIdx
                    bestStreak = 1
                }

                let consecPrevScore = matchScores[prevRow + j - 1]
                if consecPrevScore.isFinite {
                    let newStreak = streaks[prevRow + j - 1] + 1
                    let bonus = consecutiveBonus(forStreak: newStreak)
                    let consecCand = consecPrevScore + dpBaseMatchScore + bonus
                    if consecCand >= bestScore {
                        bestScore = consecCand
                        bestPrev = j - 1
                        bestStreak = newStreak
                    }
                }

                if bestScore.isFinite {
                    matchScores[currRow + j] = bestScore
                    streaks[currRow + j] = bestStreak
                    parents[currRow + j] = bestPrev
                }
            }
        }

        let lastRow = (m - 1) * n
        var bestEndScore = negInf
        var bestEndIdx = -1
        for j in (m - 1)..<n {
            let s = matchScores[lastRow + j]
            if s > bestEndScore {
                bestEndScore = s
                bestEndIdx = j
            }
        }

        guard bestEndIdx >= 0, bestEndScore.isFinite else { return nil }

        var matched = [Int](repeating: 0, count: m)
        var cursor = bestEndIdx
        for i in stride(from: m - 1, through: 0, by: -1) {
            matched[i] = cursor
            cursor = parents[i * n + cursor]
        }

        return DPResult(score: bestEndScore, matchedIndices: matched)
    }

    private static func greedyBoundarySubsequence(query: [Character], target: [TargetEntry]) -> DPResult? {
        let m = query.count
        var matched: [Int] = []
        matched.reserveCapacity(m)
        var startIdx = 0
        var totalScore: Double = 0
        var prevIdx = -1
        var streak = 0

        for i in 0..<m {
            let qi = query[i]
            let remainingNeeded = m - i - 1
            let limit = target.count - remainingNeeded
            var chosen = -1

            for j in startIdx..<limit where target[j].char == qi {
                if chosen == -1 {
                    chosen = j
                }
                if target[j].isBoundary {
                    chosen = j
                    break
                }
            }

            guard chosen >= 0 else { return nil }
            matched.append(chosen)

            if prevIdx == -1 {
                totalScore += dpBaseMatchScore
                    + (target[chosen].isBoundary ? dpBoundaryBonus : 0.0)
                    + dpLeadingPenalty * Double(chosen)
                streak = 1
            } else if chosen == prevIdx + 1 {
                streak += 1
                totalScore += dpBaseMatchScore + consecutiveBonus(forStreak: streak)
            } else {
                let skipped = chosen - prevIdx - 1
                streak = 1
                totalScore += dpBaseMatchScore
                    + (target[chosen].isBoundary ? dpBoundaryBonus : 0.0)
                    + dpGapPenalty * Double(skipped)
            }

            prevIdx = chosen
            startIdx = chosen + 1
        }

        return DPResult(score: totalScore, matchedIndices: matched)
    }

    @inline(__always)
    private static func consecutiveBonus(forStreak streak: Int) -> Double {
        let steps = max(0, min(streak - 2, dpConsecutiveMaxSteps))
        return dpConsecutiveBaseBonus + Double(steps) * dpConsecutiveStepBonus
    }

    private static func maxPossibleDPScore(length m: Int) -> Double {
        guard m > 0 else { return 0 }
        var total = dpBaseMatchScore + dpBoundaryBonus
        if m > 1 {
            for streak in 2...m {
                total += dpBaseMatchScore + consecutiveBonus(forStreak: streak)
            }
        }
        return total
    }

    // MARK: - Typo Tolerance (Bounded Damerau-Levenshtein, Unicode)

    private static func scoreTypoTolerance(
        termChars: [Character],
        nameChars: [Character],
        stemEntries: [TargetEntry],
        stemEndCount: Int,
        nameLen: Int,
        pathLen: Int
    ) -> RawMatch? {
        let qLen = termChars.count
        guard qLen >= 4 else { return nil }
        let maxDistance = qLen <= 6 ? 1 : 2

        var bestScore: Double = -Double.infinity
        var bestRange: MatchedRange?

        func considerCandidate(distance: Int, range: MatchedRange, isFullStem: Bool) {
            let base = distance == 1 ? typoDist1BaseScore : typoDist2BaseScore
            var candidateScore = base
            if isFullStem {
                candidateScore += typoStemBonus
            } else if range.lowerBound == 0 {
                candidateScore += typoLeadingTokenBonus
            }
            candidateScore -= compactnessPenalty(
                nameLen: nameLen,
                queryLen: qLen,
                pathLen: pathLen
            ) * 0.5

            if candidateScore > bestScore {
                bestScore = candidateScore
                bestRange = range
            }
        }

        if stemEndCount > 0 && abs(qLen - stemEntries.count) <= maxDistance {
            let stemLowerChars = stemEntries.map(\.char)
            if !stemLowerChars.isEmpty,
               let dist = boundedDamerauLevenshtein(termChars, stemLowerChars, maxDistance: maxDistance)
            {
                considerCandidate(
                    distance: dist,
                    range: MatchedRange(lowerBound: 0, upperBound: min(stemEndCount, nameLen)),
                    isFullStem: true
                )
            }
        }

        let tokens = tokenizeWithRanges(nameChars)
        for token in tokens {
            if abs(qLen - token.chars.count) > maxDistance { continue }
            if let dist = boundedDamerauLevenshtein(termChars, token.chars, maxDistance: maxDistance) {
                considerCandidate(
                    distance: dist,
                    range: MatchedRange(lowerBound: token.lowerBound, upperBound: token.upperBound),
                    isFullStem: false
                )
            }
        }

        guard let range = bestRange else { return nil }
        return RawMatch(
            score: clampScore(bestScore),
            ranges: [range],
            isExactOrPrefix: false,
            matchedInName: true
        )
    }

    private static func boundedDamerauLevenshtein(
        _ a: [Character],
        _ b: [Character],
        maxDistance: Int
    ) -> Int? {
        let m = a.count
        let n = b.count
        if abs(m - n) > maxDistance { return nil }
        if m == 0 { return n <= maxDistance ? n : nil }
        if n == 0 { return m <= maxDistance ? m : nil }

        let inf = maxDistance + 1
        let width = n + 1
        var prevPrev = [Int](repeating: 0, count: width)
        var prev = Array(0...n)
        var curr = [Int](repeating: inf, count: width)

        for i in 1...m {
            curr[0] = i
            var rowMin = curr[0]
            let ai = a[i - 1]

            for j in 1...n {
                let bj = b[j - 1]
                let cost = (ai == bj) ? 0 : 1

                var best = min(
                    prev[j] + 1,
                    curr[j - 1] + 1,
                    prev[j - 1] + cost
                )

                if i > 1 && j > 1 && ai == b[j - 2] && a[i - 2] == bj {
                    best = min(best, prevPrev[j - 2] + 1)
                }

                curr[j] = best
                if best < rowMin {
                    rowMin = best
                }
            }

            if rowMin > maxDistance {
                return nil
            }

            swap(&prevPrev, &prev)
            swap(&prev, &curr)
        }

        let result = prev[n]
        return result <= maxDistance ? result : nil
    }

    // MARK: - Unicode Helpers

    private static func buildEntries(from chars: [Character]) -> [TargetEntry] {
        guard !chars.isEmpty else { return [] }
        var entries: [TargetEntry] = []
        entries.reserveCapacity(chars.count)

        for i in chars.indices {
            let curr = chars[i]
            let isBoundary: Bool
            if i == 0 {
                isBoundary = true
            } else {
                let prev = chars[i - 1]
                let next: Character? = (i + 1 < chars.count) ? chars[i + 1] : nil
                isBoundary = Self.isBoundary(prev: prev, curr: curr, next: next)
            }

            let lowered = normalizeConnectors(curr.lowercased())
            var isFirstScalarChar = true
            for lc in lowered {
                entries.append(
                    TargetEntry(
                        char: lc,
                        sourceIndex: i,
                        isBoundary: isBoundary && isFirstScalarChar
                    )
                )
                isFirstScalarChar = false
            }
        }
        return entries
    }

    @inline(__always)
    private static func isBoundary(prev: Character, curr: Character, next: Character?) -> Bool {
        if prev == "/" || prev == "-" || prev == "_" || prev == "." || prev.isWhitespace {
            return true
        }
        if !prev.isLetter && !prev.isNumber {
            return true
        }
        if prev.isLowercase && curr.isUppercase {
            return true
        }
        if (prev.isLetter && curr.isNumber) || (prev.isNumber && curr.isLetter) {
            return true
        }
        if prev.isUppercase && curr.isUppercase && (next?.isLowercase == true) {
            return true
        }
        return false
    }

    private static func stemCharacterCount(nameChars: [Character], ext: String) -> Int {
        guard !ext.isEmpty else { return nameChars.count }
        let suffix = "." + ext.lowercased()
        let suffixChars = Array(suffix)
        guard nameChars.count > suffixChars.count else { return nameChars.count }

        let start = nameChars.count - suffixChars.count
        let tail = String(nameChars[start...]).lowercased()
        if tail == suffix {
            return start
        }
        return nameChars.count
    }

    private static func buildStemEntries(
        from nameEntries: [TargetEntry],
        stemEndCount: Int
    ) -> [TargetEntry] {
        guard stemEndCount > 0 else { return [] }
        if let endPos = nameEntries.firstIndex(where: { $0.sourceIndex >= stemEndCount }) {
            return Array(nameEntries[..<endPos])
        }
        return nameEntries
    }

    private static func entriesStartWith(_ entries: [TargetEntry], prefix: [Character]) -> Bool {
        guard prefix.count <= entries.count else { return false }
        for i in prefix.indices {
            if entries[i].char != prefix[i] {
                return false
            }
        }
        return true
    }

    private static func findBoundarySubstring(
        _ needle: [Character],
        in haystack: [TargetEntry],
        requireBoundary: Bool
    ) -> Int? {
        let m = needle.count
        let n = haystack.count
        guard m > 0, m <= n else { return nil }
        let lastStart = n - m
        let first = needle[0]
        var firstAnyMatch: Int?

        for start in 0...lastStart where haystack[start].char == first {
            var matched = true
            for offset in 1..<m where haystack[start + offset].char != needle[offset] {
                matched = false
                break
            }
            if matched {
                if haystack[start].isBoundary {
                    return start
                }
                if !requireBoundary && firstAnyMatch == nil {
                    firstAnyMatch = start
                }
            }
        }
        return firstAnyMatch
    }

    @inline(__always)
    private static func isSpecialConnector(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (v >= 0x2010 && v <= 0x2015) || v == 0x00A0
    }

    @inline(__always)
    private static func normalizedConnector(_ scalar: Unicode.Scalar) -> Unicode.Scalar? {
        let v = scalar.value
        if v >= 0x2010 && v <= 0x2015 {
            return Unicode.Scalar(0x2D)
        }
        if v == 0x00A0 {
            return Unicode.Scalar(0x20)
        }
        return nil
    }

    private static func normalizeConnectors(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { isSpecialConnector($0) }) else {
            return text
        }
        var result = String()
        result.reserveCapacity(text.utf8.count)
        for scalar in text.unicodeScalars {
            result.unicodeScalars.append(normalizedConnector(scalar) ?? scalar)
        }
        return result
    }

    private static func computeNameStartInPath(
        pathChars: [Character],
        nameChars: [Character]
    ) -> Int? {
        guard !nameChars.isEmpty, pathChars.count >= nameChars.count else { return nil }
        var pCount = pathChars.count
        while pCount > 1 && pathChars[pCount - 1] == "/" {
            pCount -= 1
        }
        guard pCount >= nameChars.count else { return nil }
        let start = pCount - nameChars.count
        for i in 0..<nameChars.count {
            if pathChars[start + i] != nameChars[i] {
                return nil
            }
        }
        return start
    }

    private static func mapPathIndicesToNameRanges(
        startEntry: Int,
        endEntry: Int,
        pathEntries: [TargetEntry],
        nameStartInPath: Int?,
        nameLen: Int
    ) -> [MatchedRange] {
        guard let nameStart = nameStartInPath, nameLen > 0 else { return [] }
        var ranges: [MatchedRange] = []
        for idx in startEntry..<endEntry {
            let src = pathEntries[idx].sourceIndex
            if src >= nameStart {
                let local = src - nameStart
                if local >= 0 && local < nameLen {
                    ranges.append(MatchedRange(lowerBound: local, upperBound: local + 1))
                }
            }
        }
        return ranges
    }

    private static func tokenizeWithRanges(_ chars: [Character]) -> [IndexedToken] {
        guard !chars.isEmpty else { return [] }

        var tokens: [IndexedToken] = []
        var tokenStart: Int?

        func flush(upTo end: Int) {
            guard let start = tokenStart, start < end else {
                tokenStart = nil
                return
            }
            let lowerChars = Array(String(chars[start..<end]).lowercased())
            if !lowerChars.isEmpty {
                tokens.append(IndexedToken(chars: lowerChars, lowerBound: start, upperBound: end))
            }
            tokenStart = nil
        }

        for i in chars.indices {
            let curr = chars[i]
            let isLetter = curr.isLetter
            let isNumber = curr.isNumber

            guard isLetter || isNumber else {
                flush(upTo: i)
                continue
            }

            guard tokenStart != nil else {
                tokenStart = i
                continue
            }

            let prev = chars[i - 1]
            let next: Character? = (i + 1 < chars.count) ? chars[i + 1] : nil

            let shouldSplit: Bool
            if (prev.isLetter && isNumber) || (prev.isNumber && isLetter) {
                shouldSplit = true
            } else if prev.isLowercase && curr.isUppercase {
                shouldSplit = true
            } else if prev.isUppercase && curr.isUppercase && (next?.isLowercase == true) {
                shouldSplit = true
            } else {
                shouldSplit = false
            }

            if shouldSplit {
                flush(upTo: i)
                tokenStart = i
            }
        }

        flush(upTo: chars.count)
        return tokens
    }

    @inline(__always)
    private static func compactnessPenalty(nameLen: Int, queryLen: Int, pathLen: Int) -> Double {
        let extraName = max(0, nameLen - queryLen)
        let namePenalty = min(maxNameCompactnessPenalty, Double(extraName) * nameCompactnessRate)
        let pathPenalty = min(maxPathCompactnessPenalty, Double(pathLen) * pathCompactnessRate)
        return namePenalty + pathPenalty
    }

    @inline(__always)
    private static func clampScore(_ value: Double) -> Double {
        max(minScore, min(maxScore, value))
    }

    private static func coalesceRanges(_ ranges: [MatchedRange], maxCount: Int) -> [MatchedRange] {
        guard maxCount > 0, !ranges.isEmpty else { return [] }

        var valid: [MatchedRange] = []
        valid.reserveCapacity(ranges.count)
        for range in ranges {
            let lo = max(0, min(range.lowerBound, maxCount))
            let hi = max(0, min(range.upperBound, maxCount))
            if lo < hi {
                valid.append(MatchedRange(lowerBound: lo, upperBound: hi))
            }
        }
        guard !valid.isEmpty else { return [] }

        valid.sort {
            if $0.lowerBound != $1.lowerBound {
                return $0.lowerBound < $1.lowerBound
            }
            return $0.upperBound < $1.upperBound
        }

        var merged: [MatchedRange] = []
        merged.reserveCapacity(valid.count)
        var current = valid[0]

        for i in 1..<valid.count {
            let next = valid[i]
            if next.lowerBound <= current.upperBound {
                current = MatchedRange(
                    lowerBound: current.lowerBound,
                    upperBound: max(current.upperBound, next.upperBound)
                )
            } else {
                merged.append(current)
                current = next
            }
        }
        merged.append(current)
        return merged
    }
}
