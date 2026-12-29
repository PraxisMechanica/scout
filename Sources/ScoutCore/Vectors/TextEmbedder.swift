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

    public let modelID: String = "hybrid-nlword-300+ngram-64-v1"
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
            let lower = entry.term.lowercased()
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

        struct PendingMiss {
            let index: Int
            let term: String
            let singularFallback: String?
            let cachedSingular: [Float]??
        }

        let finalTerms = normalizedTerms
        var (semanticVectors, misses) = cacheLock.withLock { cache -> ([[Float]?], [PendingMiss]) in
            var resolved = [[Float]?](repeating: nil, count: finalTerms.count)
            var pending: [PendingMiss] = []
            for (index, entry) in finalTerms.enumerated() {
                if let hit = cache.get(entry.term) {
                    resolved[index] = hit
                } else {
                    let singular: String? = (entry.term.count > 3 && entry.term.hasSuffix("s"))
                        ? String(entry.term.dropLast())
                        : nil
                    let cachedSingular: [Float]?? = singular.flatMap { cache.get($0) }
                    pending.append(
                        PendingMiss(
                            index: index,
                            term: entry.term,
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

        var output = [Float](repeating: 0, count: Self.totalDim)
        var paddedBytes: [UInt8] = []
        paddedBytes.reserveCapacity(64)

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
                    scratch: &paddedBytes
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
        for lower: String,
        weight: Float,
        into ngramBase: UnsafeMutablePointer<Float>,
        scratch: inout [UInt8]
    ) {
        scratch.removeAll(keepingCapacity: true)
        scratch.append(UInt8(ascii: "^"))
        scratch.append(contentsOf: lower.utf8)
        scratch.append(UInt8(ascii: "$"))

        let paddedCount = scratch.count
        scratch.withUnsafeBufferPointer { buf in
            guard let bytes = buf.baseAddress else { return }

            if paddedCount >= 3 {
                for start in 0...(paddedCount - 3) {
                    let hash = fnv1aSplitMix64(bytes: bytes, start: start, length: 3)
                    let bucket = Int(hash & UInt64(ngramDim - 1))
                    let sign: Float = (hash & (UInt64(1) << 63)) == 0 ? 1.0 : -1.0
                    ngramBase[bucket] += sign * weight
                }
            }

            // Include the raw 2-gram for 2-character tokens (e.g., "go", "ai", "db").
            if lower.count == 2 && paddedCount == 4 {
                let hash = fnv1aSplitMix64(bytes: bytes, start: 1, length: 2)
                let bucket = Int(hash & UInt64(ngramDim - 1))
                let sign: Float = (hash & (UInt64(1) << 63)) == 0 ? 1.0 : -1.0
                ngramBase[bucket] += sign * weight
            }
        }
    }

    @inline(__always)
    private static func fnv1aSplitMix64(
        bytes: UnsafePointer<UInt8>,
        start: Int,
        length: Int
    ) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        let end = start + length
        var i = start
        while i < end {
            h ^= UInt64(bytes[i])
            h &*= 0x100000001b3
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
