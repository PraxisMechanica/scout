import Accelerate
import Foundation
import NaturalLanguage
import os

/// Hybrid word + character n-gram embedder combining Apple's `NLEmbedding` English
/// word vectors with a deterministic signed character n-gram hash projection.
///
/// Vector layout (368 `Float`s, 1472 bytes, 16-byte SIMD aligned):
/// - `0..<300`: L2-normalized semantic mean-pooled `NLEmbedding` block scaled by `semanticWeight`
/// - `300..<364`: L2-normalized signed 64-dim character n-gram projection scaled by
///   `hasSemantic ? ngramWeight : 1.0`
/// - `364..<368`: zero padding for 16-byte SIMD alignment
///
/// Returned vectors are always finite and L2-normalized to unit length (`||v||_2 == 1.0`).
public final class HybridWordEmbedder: TextEmbedder, @unchecked Sendable {
    public static let semanticDim: Int = 300
    public static let ngramOffset: Int = 300
    public static let ngramDim: Int = 64
    public static let totalDim: Int = 368
    public static let defaultCacheCapacity: Int = 60_000
    private static let minNorm: Float = 1e-6

    struct QueryTokenProfile: Sendable {
        let term: String
        let isInVocabulary: Bool
        let hasDigits: Bool
        let hasSeparators: Bool
    }

    /// Returns `true` when `vector` matches `HybridWordEmbedder`'s layout and has
    /// non-zero energy in the English `NLEmbedding` semantic block (`0..<semanticDim`).
    public static func hasSemanticSignal(in vector: [Float]) -> Bool {
        guard vector.count == totalDim else { return false }
        var sumSq: Float = 0
        vector.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return }
            vDSP_svesq(base, 1, &sumSq, vDSP_Length(semanticDim))
        }
        guard sumSq.isFinite else { return false }
        return sumSq.squareRoot() > 1e-4
    }

    public let modelID: String = "hybrid-nlword-300+ngram-64-v2"
    public let dimension: Int = HybridWordEmbedder.totalDim
    public let semanticWeight: Float
    public let ngramWeight: Float

    private struct TokenCache: Sendable {
        let halfCapacity: Int
        var current: [String: [Float]?] = [:]
        var previous: [String: [Float]?] = [:]

        mutating func get(_ key: String) -> [Float]?? {
            if let hit = current[key] {
                return .some(hit)
            }
            if let hit = previous[key] {
                if current.count >= halfCapacity {
                    previous = current
                    current.removeAll(keepingCapacity: true)
                }
                current[key] = .some(hit)
                return .some(hit)
            }
            return nil
        }

        mutating func set(_ key: String, value: [Float]?) {
            if current[key] == nil && current.count >= halfCapacity {
                previous = current
                current.removeAll(keepingCapacity: true)
            }
            current[key] = .some(value)
        }
    }

    private let cacheLock: OSAllocatedUnfairLock<TokenCache>
    private let embeddingLock = NSLock()
    private var didLoadEmbedding = false
    private var embedding: NLEmbedding?

    public init(semanticWeight: Float = 0.82, ngramWeight: Float = 0.18) {
        self.semanticWeight = semanticWeight
        self.ngramWeight = ngramWeight
        self.cacheLock = OSAllocatedUnfairLock(
            initialState: TokenCache(halfCapacity: max(1, Self.defaultCacheCapacity / 2))
        )
    }

    public func embed(text: String) -> [Float]? {
        let tokens = PathTokenizer.tokenize(text)
        guard !tokens.isEmpty else { return nil }
        let weighted = tokens.map { (term: $0, weight: Float(1.0)) }
        return embed(weightedTerms: weighted)
    }

    public func embed(weightedTerms: [(term: String, weight: Float)]) -> [Float]? {
        guard !weightedTerms.isEmpty else { return nil }

        var normalizedTerms: [(term: String, weight: Float)] = []
        normalizedTerms.reserveCapacity(weightedTerms.count)

        for entry in weightedTerms {
            guard entry.weight.isFinite, entry.weight > 0 else { continue }
            let lower = entry.term.precomposedStringWithCanonicalMapping.lowercased()
            guard !lower.isEmpty else { continue }
            if lower.count == 1, let ch = lower.first, !ch.isLetter && !ch.isNumber {
                continue
            }
            if !lower.contains(where: { $0.isLetter || $0.isNumber }) {
                continue
            }
            normalizedTerms.append((term: lower, weight: entry.weight))
        }

        guard !normalizedTerms.isEmpty else { return nil }

        let semanticVectors = resolveSemanticVectors(for: normalizedTerms.map(\.term))

        var output = [Float](repeating: 0, count: Self.totalDim)
        var paddedScalars: [UInt32] = []
        paddedScalars.reserveCapacity(64)

        var sawSemanticMatch = false

        output.withUnsafeMutableBufferPointer { dst in
            guard let base = dst.baseAddress else { return }
            let semanticBase = base
            let ngramBase = base.advanced(by: Self.ngramOffset)

            for (index, entry) in normalizedTerms.enumerated() {
                var weight = entry.weight

                if let semanticVec = semanticVectors[index] {
                    sawSemanticMatch = true
                    semanticVec.withUnsafeBufferPointer { src in
                        guard let srcBase = src.baseAddress else { return }
                        vDSP_vsma(
                            srcBase,
                            1,
                            &weight,
                            semanticBase,
                            1,
                            semanticBase,
                            1,
                            vDSP_Length(Self.semanticDim)
                        )
                    }
                }

                Self.accumulateCharNgrams(
                    for: entry.term,
                    weight: weight,
                    into: ngramBase,
                    scratch: &paddedScalars
                )
            }

            let hasSemantic = sawSemanticMatch
                && Self.l2Normalize(semanticBase, count: Self.semanticDim, scale: semanticWeight)

            let targetNgramScale: Float = hasSemantic ? ngramWeight : 1.0
            _ = Self.l2Normalize(ngramBase, count: Self.ngramDim, scale: targetNgramScale)
        }

        var finalNormalized = output
        let ok = finalNormalized.withUnsafeMutableBufferPointer { dst -> Bool in
            guard let base = dst.baseAddress else { return false }
            return Self.l2Normalize(base, count: Self.totalDim, scale: 1.0)
        }

        return ok ? finalNormalized : nil
    }

    private static let sharedProfiler = HybridWordEmbedder()

    static func profileQueryTokens(_ queryText: String, using embedder: HybridWordEmbedder? = nil) -> [QueryTokenProfile] {
        (embedder ?? sharedProfiler).profileQueryTokens(queryText)
    }

    func profileQueryTokens(_ queryText: String) -> [QueryTokenProfile] {
        let trimmed = queryText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let rawParts = trimmed.split(whereSeparator: \.isWhitespace)
        guard !rawParts.isEmpty else { return [] }

        var pendingEntries: [(term: String, hasDigits: Bool, hasSeparators: Bool)] = []
        pendingEntries.reserveCapacity(rawParts.count)

        for rawPart in rawParts {
            // NFC-normalize before trimming so NFD combining marks (e.g. cafe + U+0301) are preserved.
            let nfc = rawPart.precomposedStringWithCanonicalMapping
            let part = Self.trimOuterPunctuation(nfc[...])
            guard !part.isEmpty else { continue }

            let normalized = PathTokenizer.normalizeForStemMatch(part)
            guard !normalized.isEmpty else { continue }
            guard normalized.unicodeScalars.contains(where: { $0.properties.isAlphabetic || $0.properties.numericType != nil }) else {
                continue
            }

            let hasDigits = normalized.unicodeScalars.contains { $0.properties.numericType != nil }
            let hasSeparators = normalized.unicodeScalars.contains {
                !$0.properties.isAlphabetic
                    && $0.properties.numericType == nil
                    && $0.properties.generalCategory != .nonspacingMark
            }

            if !hasDigits && !hasSeparators {
                let split = PathTokenizer.tokenize(part)
                if split.count > 1 {
                    for sub in split {
                        pendingEntries.append((term: sub, hasDigits: false, hasSeparators: false))
                    }
                    continue
                }
            }

            pendingEntries.append((term: normalized, hasDigits: hasDigits, hasSeparators: hasSeparators))
        }

        guard !pendingEntries.isEmpty else { return [] }

        let lookupTerms = pendingEntries.compactMap { entry -> String? in
            (!entry.hasDigits && !entry.hasSeparators) ? entry.term : nil
        }
        let semanticLookup = lookupTerms.isEmpty ? [] : resolveSemanticVectors(for: lookupTerms)
        var lookupIndex = 0

        var profiles: [QueryTokenProfile] = []
        profiles.reserveCapacity(pendingEntries.count)
        for entry in pendingEntries {
            let inVocab: Bool
            if !entry.hasDigits && !entry.hasSeparators {
                inVocab = semanticLookup[lookupIndex] != nil
                lookupIndex += 1
            } else {
                inVocab = false
            }
            profiles.append(
                QueryTokenProfile(
                    term: entry.term,
                    isInVocabulary: inVocab,
                    hasDigits: entry.hasDigits,
                    hasSeparators: entry.hasSeparators
                )
            )
        }
        return profiles
    }

    private func resolveSemanticVectors(for terms: [String]) -> [[Float]?] {
        struct PendingMiss {
            let index: Int
            let term: String
            let singularFallback: String?
            let cachedSingular: [Float]??
        }

        var (semanticVectors, misses) = cacheLock.withLock { cache -> ([[Float]?], [PendingMiss]) in
            var resolved = [[Float]?](repeating: nil, count: terms.count)
            var pending: [PendingMiss] = []
            for (index, term) in terms.enumerated() {
                if let hit = cache.get(term) {
                    resolved[index] = hit
                } else {
                    let singular: String? = (term.count > 3 && term.hasSuffix("s"))
                        ? String(term.dropLast())
                        : nil
                    let cachedSingular: [Float]?? = singular.flatMap { cache.get($0) }
                    pending.append(
                        PendingMiss(
                            index: index,
                            term: term,
                            singularFallback: singular,
                            cachedSingular: cachedSingular
                        )
                    )
                }
            }
            return (resolved, pending)
        }

        if !misses.isEmpty {
            let missSnapshot = misses
            var newlyResolved: [(term: String, vector: [Float]?)] = []
            let fetchedByIndex: [[Float]?]? = embeddingLock.withLock {
                if !didLoadEmbedding {
                    didLoadEmbedding = true
                    let loaded = NLEmbedding.wordEmbedding(for: .english)
                    if let loaded, loaded.dimension == Self.semanticDim {
                        embedding = loaded
                    }
                }

                guard let embedding else {
                    return nil
                }

                var localResolved: [String: [Float]?] = [:]
                var results: [[Float]?] = []
                results.reserveCapacity(missSnapshot.count)
                newlyResolved.reserveCapacity(missSnapshot.count)

                for miss in missSnapshot {
                    if let already = localResolved[miss.term] {
                        results.append(already)
                        continue
                    }

                    var vector = Self.fetchFloatVector(for: miss.term, embedding: embedding)
                    if vector == nil, let singular = miss.singularFallback {
                        if let cachedSingular = miss.cachedSingular {
                            vector = cachedSingular
                        } else {
                            vector = Self.fetchFloatVector(for: singular, embedding: embedding)
                        }
                    }

                    localResolved[miss.term] = .some(vector)
                    newlyResolved.append((term: miss.term, vector: vector))
                    results.append(vector)
                }
                return results
            }

            if let fetchedByIndex {
                for (missPos, miss) in misses.enumerated() {
                    semanticVectors[miss.index] = fetchedByIndex[missPos]
                }
                let finalNewlyResolved = newlyResolved
                if !finalNewlyResolved.isEmpty {
                    cacheLock.withLock { cache in
                        for item in finalNewlyResolved {
                            cache.set(item.term, value: item.vector)
                        }
                    }
                }
            }
        }

        return semanticVectors
    }

    private static func trimOuterPunctuation(_ slice: Substring) -> String {
        let scalars = slice.unicodeScalars
        var start = scalars.startIndex
        var end = scalars.endIndex
        while start < end {
            let s = scalars[start]
            if s.properties.isAlphabetic || s.properties.numericType != nil {
                break
            }
            start = scalars.index(after: start)
        }
        while end > start {
            let prev = scalars.index(before: end)
            let s = scalars[prev]
            if s.properties.isAlphabetic || s.properties.numericType != nil {
                break
            }
            end = prev
        }
        return String(scalars[start..<end])
    }

    private static func fetchFloatVector(for token: String, embedding: NLEmbedding) -> [Float]? {
        guard let doubles = embedding.vector(for: token),
              doubles.count == semanticDim else {
            return nil
        }

        var floats = [Float](repeating: 0, count: semanticDim)
        for i in 0..<semanticDim {
            let value = Float(doubles[i])
            guard value.isFinite else { return nil }
            floats[i] = value
        }
        return floats
    }

    private static func accumulateCharNgrams(
        for nfcLower: String,
        weight: Float,
        into ngramBase: UnsafeMutablePointer<Float>,
        scratch: inout [UInt32]
    ) {
        scratch.removeAll(keepingCapacity: true)
        scratch.append(0x5E) // '^'
        var scalarCount = 0
        for scalar in nfcLower.unicodeScalars {
            scratch.append(scalar.value)
            scalarCount += 1
        }
        scratch.append(0x24) // '$'

        let paddedCount = scratch.count
        scratch.withUnsafeBufferPointer { buf in
            guard let scalars = buf.baseAddress else { return }

            if paddedCount >= 3 {
                for start in 0...(paddedCount - 3) {
                    let hash = fnv1aSplitMix64(scalars: scalars, start: start, length: 3)
                    let bucket = Int(hash & UInt64(ngramDim - 1))
                    let sign: Float = (hash & (UInt64(1) << 63)) == 0 ? 1.0 : -1.0
                    ngramBase[bucket] += sign * weight
                }
            }

            // Include the raw 2-gram for 2-scalar tokens (e.g., "go", "ai", "db", "保密", "ﾒﾓ").
            if scalarCount == 2 && paddedCount == 4 {
                let hash = fnv1aSplitMix64(scalars: scalars, start: 1, length: 2)
                let bucket = Int(hash & UInt64(ngramDim - 1))
                let sign: Float = (hash & (UInt64(1) << 63)) == 0 ? 1.0 : -1.0
                ngramBase[bucket] += sign * weight
            }
        }
    }

    @inline(__always)
    private static func fnv1aSplitMix64(
        scalars: UnsafePointer<UInt32>,
        start: Int,
        length: Int
    ) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        let end = start + length
        var i = start
        while i < end {
            let code = scalars[i]
            if code < 0x80 {
                // Keep ASCII n-gram hashing identical to single-byte FNV-1a.
                h ^= UInt64(code)
                h &*= 0x100000001b3
            } else {
                // Mix non-ASCII Unicode scalar code point cleanly with tag byte 0xFF
                // so multi-byte scalar boundaries can never alias with UTF-8 byte windows.
                h ^= 0xFF
                h &*= 0x100000001b3
                h ^= UInt64(code & 0xFF)
                h &*= 0x100000001b3
                h ^= UInt64((code >> 8) & 0xFF)
                h &*= 0x100000001b3
                h ^= UInt64((code >> 16) & 0xFF)
                h &*= 0x100000001b3
            }
            i &+= 1
        }
        // SplitMix64 finalizer for uniform bucket and sign bit distribution.
        h ^= h >> 30
        h &*= 0xbf58476d1ce4e5b9
        h ^= h >> 27
        h &*= 0x94d049bb133111eb
        h ^= h >> 31
        return h
    }

    fileprivate static func l2Normalize(
        _ base: UnsafeMutablePointer<Float>,
        count: Int,
        scale: Float
    ) -> Bool {
        var sumSq: Float = 0
        vDSP_svesq(base, 1, &sumSq, vDSP_Length(count))
        guard sumSq.isFinite else { return false }
        let norm = sumSq.squareRoot()
        guard norm.isFinite, norm >= minNorm else { return false }
        var divisor = norm
        vDSP_vsdiv(base, 1, &divisor, base, 1, vDSP_Length(count))
        if scale != 1.0 {
            var factor = scale
            vDSP_vsmul(base, 1, &factor, base, 1, vDSP_Length(count))
        }
        return true
    }
}

/// Extensible English sentence embedder wrapping Apple's `NLEmbedding.sentenceEmbedding(for: .english)`
/// for future file-content chunk indexing.
public final class SentenceEmbedder: TextEmbedder, @unchecked Sendable {
    public static let embeddingDimension: Int = 512

    public let modelID: String = "nl-sentence-en-512-v1"
    public let dimension: Int = SentenceEmbedder.embeddingDimension

    private let embeddingLock = NSLock()
    private var didLoadEmbedding = false
    private var embedding: NLEmbedding?

    public init() {}

    public func embed(text: String) -> [Float]? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let doubles: [Double]? = embeddingLock.withLock {
            if !didLoadEmbedding {
                didLoadEmbedding = true
                let loaded = NLEmbedding.sentenceEmbedding(for: .english)
                if let loaded, loaded.dimension == Self.embeddingDimension {
                    embedding = loaded
                }
            }
            return embedding?.vector(for: trimmed)
        }

        guard let doubles, doubles.count == Self.embeddingDimension else {
            return nil
        }

        var floats = [Float](repeating: 0, count: Self.embeddingDimension)
        for i in 0..<Self.embeddingDimension {
            let value = Float(doubles[i])
            guard value.isFinite else { return nil }
            floats[i] = value
        }

        let ok = floats.withUnsafeMutableBufferPointer { dst -> Bool in
            guard let base = dst.baseAddress else { return false }
            return HybridWordEmbedder.l2Normalize(base, count: Self.embeddingDimension, scale: 1.0)
        }

        return ok ? floats : nil
    }

    public func embed(weightedTerms: [(term: String, weight: Float)]) -> [Float]? {
        let parts = weightedTerms
            .map { $0.term.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !parts.isEmpty else { return nil }
        return embed(text: parts.joined(separator: " "))
    }
}
