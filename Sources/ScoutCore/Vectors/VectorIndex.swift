import Accelerate
import Foundation
import os

public struct VectorHit: Sendable, Hashable {
    public let itemID: Int64
    public let similarity: Float

    public init(itemID: Int64, similarity: Float) {
        self.itemID = itemID
        self.similarity = similarity
    }
}

/// Thread-safe, dense row-major vector similarity index backed by `Accelerate` (`cblas_sgemv`).
///
/// All stored rows are strictly L2-normalized so a single matrix-vector product yields cosine
/// similarities for every indexed item. Deletions use swap-with-last compaction so the matrix
/// stays completely dense with zero holes.
public final class VectorIndex: @unchecked Sendable {
    private static let minNorm: Float = 1e-6

    private struct Storage: Sendable {
        var matrix: [Float] = []
        var rowItemIDs: [Int64] = []
        var itemIDToRow: [Int64: Int] = [:]
        var scoreBuffer: [Float] = []
    }

    public let dimension: Int
    private let lock = OSAllocatedUnfairLock(initialState: Storage())

    public init(dimension: Int) {
        self.dimension = dimension
    }

    public var count: Int {
        lock.withLock { $0.rowItemIDs.count }
    }

    /// Replaces the entire index in a single allocation and lock acquisition.
    /// Entries with wrong dimension, non-finite values, or near-zero norm are ignored.
    public func rebuild(entries: [(itemID: Int64, vector: [Float])]) {
        guard dimension > 0 else {
            lock.withLock { storage in
                storage.matrix.removeAll(keepingCapacity: false)
                storage.rowItemIDs.removeAll(keepingCapacity: false)
                storage.itemIDToRow.removeAll(keepingCapacity: false)
                storage.scoreBuffer.removeAll(keepingCapacity: false)
            }
            return
        }

        let dim = dimension
        var matrix: [Float] = []
        var rowItemIDs: [Int64] = []
        var itemIDToRow: [Int64: Int] = [:]
        var scratch = [Float](repeating: 0, count: dim)

        matrix.reserveCapacity(entries.count * dim)
        rowItemIDs.reserveCapacity(entries.count)
        itemIDToRow.reserveCapacity(entries.count)

        for entry in entries {
            guard Self.normalize(entry.vector, dimension: dim, into: &scratch) else {
                continue
            }

            if let existingRow = itemIDToRow[entry.itemID] {
                Self.writeRow(scratch, into: &matrix, row: existingRow, dimension: dim)
            } else {
                let row = rowItemIDs.count
                rowItemIDs.append(entry.itemID)
                itemIDToRow[entry.itemID] = row
                matrix.append(contentsOf: scratch)
            }
        }

        let finalMatrix = matrix
        let finalRowItemIDs = rowItemIDs
        let finalItemIDToRow = itemIDToRow

        lock.withLock { storage in
            storage.matrix = finalMatrix
            storage.rowItemIDs = finalRowItemIDs
            storage.itemIDToRow = finalItemIDToRow
            if storage.scoreBuffer.count < finalRowItemIDs.count {
                storage.scoreBuffer = [Float](repeating: 0, count: finalRowItemIDs.count)
            }
            Self.compactIfNeededLocked(&storage, dimension: dim, forceScoreBufferCheck: true)
        }
    }

    /// Pre-reserves dense storage for at least `minimumRows` vectors to avoid repeated reallocations.
    public func reserveCapacity(minimumRows: Int) {
        guard dimension > 0, minimumRows > 0 else { return }
        let dim = dimension
        let (minimumFloats, overflow) = minimumRows.multipliedReportingOverflow(by: dim)
        guard !overflow else { return }
        lock.withLock { storage in
            if minimumRows > storage.rowItemIDs.capacity {
                storage.rowItemIDs.reserveCapacity(minimumRows)
            }
            if minimumFloats > storage.matrix.capacity {
                storage.matrix.reserveCapacity(minimumFloats)
            }
            if minimumRows > storage.itemIDToRow.capacity {
                storage.itemIDToRow.reserveCapacity(minimumRows)
            }
        }
    }

    /// Inserts or overwrites a single vector entry.
    /// Invalid (wrong dimension, non-finite, or zero) vectors are ignored.
    public func upsert(itemID: Int64, vector: [Float]) {
        guard dimension > 0 else { return }
        let dim = dimension
        var normalized = [Float](repeating: 0, count: dim)
        guard Self.normalize(vector, dimension: dim, into: &normalized) else {
            return
        }

        let finalNormalized = normalized
        lock.withLock { storage in
            Self.upsertNormalizedLocked(
                itemID: itemID,
                normalized: finalNormalized,
                offset: 0,
                dimension: dim,
                storage: &storage
            )
        }
    }

    /// Inserts or overwrites a batch of vector entries using a single lock acquisition.
    /// Invalid (wrong dimension, non-finite, or zero) vectors are ignored.
    public func upsertBatch(_ entries: [(itemID: Int64, vector: [Float])]) {
        guard dimension > 0, !entries.isEmpty else { return }
        let dim = dimension

        var validItemIDs: [Int64] = []
        var flatNormalized: [Float] = []
        var scratch = [Float](repeating: 0, count: dim)

        validItemIDs.reserveCapacity(entries.count)
        flatNormalized.reserveCapacity(entries.count * dim)

        for entry in entries {
            guard Self.normalize(entry.vector, dimension: dim, into: &scratch) else {
                continue
            }
            validItemIDs.append(entry.itemID)
            flatNormalized.append(contentsOf: scratch)
        }

        guard !validItemIDs.isEmpty else { return }

        let finalItemIDs = validItemIDs
        let finalNormalized = flatNormalized

        lock.withLock { storage in
            var newCount = 0
            for id in finalItemIDs where storage.itemIDToRow[id] == nil {
                newCount += 1
            }

            if newCount > 0 {
                let neededMatrix = storage.matrix.count + newCount * dim
                if neededMatrix > storage.matrix.capacity {
                    storage.matrix.reserveCapacity(
                        max(neededMatrix, max(dim * 256, storage.matrix.capacity * 2))
                    )
                }
                let neededRows = storage.rowItemIDs.count + newCount
                if neededRows > storage.rowItemIDs.capacity {
                    storage.rowItemIDs.reserveCapacity(
                        max(neededRows, max(256, storage.rowItemIDs.capacity * 2))
                    )
                }
            }

            for index in 0..<finalItemIDs.count {
                Self.upsertNormalizedLocked(
                    itemID: finalItemIDs[index],
                    normalized: finalNormalized,
                    offset: index * dim,
                    dimension: dim,
                    storage: &storage
                )
            }
        }
    }

    /// Removes an item using swap-with-last compaction so the matrix remains dense.
    public func remove(itemID: Int64) {
        guard dimension > 0 else { return }
        let dim = dimension
        lock.withLock { storage in
            Self.removeLocked(itemID: itemID, dimension: dim, storage: &storage)
            Self.compactIfNeededLocked(&storage, dimension: dim)
        }
    }

    /// Removes multiple items in a single lock acquisition using swap-with-last compaction.
    public func removeBatch(_ itemIDs: [Int64]) {
        guard dimension > 0, !itemIDs.isEmpty else { return }
        let dim = dimension
        lock.withLock { storage in
            for itemID in itemIDs {
                Self.removeLocked(itemID: itemID, dimension: dim, storage: &storage)
            }
            Self.compactIfNeededLocked(&storage, dimension: dim)
        }
    }

    /// Searches for up to `topK` items with cosine similarity `>= minSimilarity`, sorted descending.
    public func search(
        queryVector: [Float],
        topK: Int,
        minSimilarity: Float = 0.36
    ) -> [VectorHit] {
        search(
            queryVector: queryVector,
            topK: topK,
            minSimilarity: minSimilarity,
            where: { _ in true }
        )
    }

    /// Searches for up to `topK` eligible items with cosine similarity `>= minSimilarity`, sorted descending.
    public func search(
        queryVector: [Float],
        topK: Int,
        minSimilarity: Float = 0.36,
        where isEligible: (Int64) -> Bool
    ) -> [VectorHit] {
        guard dimension > 0,
              topK > 0,
              !minSimilarity.isNaN,
              minSimilarity <= 1.0
        else {
            return []
        }

        let dim = dimension
        var normalizedQuery = [Float](repeating: 0, count: dim)
        guard Self.normalize(queryVector, dimension: dim, into: &normalizedQuery) else {
            return []
        }

        let finalQuery = normalizedQuery
        return lock.withLockUnchecked { storage -> [VectorHit] in
            let rowCount = storage.rowItemIDs.count
            guard rowCount > 0 else { return [] }
            Self.scoreRowsLocked(&storage, query: finalQuery, offset: 0, columns: dim, dimension: dim)
            return Self.selectTopK(
                scores: storage.scoreBuffer,
                rowItemIDs: storage.rowItemIDs,
                rowCount: rowCount,
                topK: min(topK, rowCount),
                minSimilarity: minSimilarity,
                isEligible: isEligible
            )
        }
    }

    /// Searches a contiguous sub-slice `[offset, offset + length)` using cosine similarity
    /// over that slice alone, with overflow-safe bounds checks and inline eligibility filtering.
    public func searchNgramSlice(
        queryVector: [Float],
        offset: Int = 300,
        length: Int = 64,
        topK: Int,
        minSimilarity: Float = 0.36
    ) -> [VectorHit] {
        searchNgramSlice(queryVector: queryVector, offset: offset, length: length, topK: topK, minSimilarity: minSimilarity) { _ in true }
    }

    /// Searches a contiguous sub-slice `[offset, offset + length)` using cosine similarity
    /// over that slice alone, with overflow-safe bounds checks and inline eligibility filtering.
    public func searchNgramSlice(
        queryVector: [Float],
        offset: Int = 300,
        length: Int = 64,
        topK: Int,
        minSimilarity: Float = 0.36,
        where isEligible: (Int64) -> Bool
    ) -> [VectorHit] {
        guard dimension > 0, topK > 0, length > 0, offset >= 0, offset <= dimension,
              length <= dimension - offset, queryVector.count == dimension,
              !minSimilarity.isNaN, minSimilarity <= 1.0
        else { return [] }

        let dim = dimension
        let sliceLen = vDSP_Length(length)
        var normalizedQuerySlice = [Float](repeating: 0, count: length)
        guard Self.normalizeSlice(queryVector, offset: offset, length: length, into: &normalizedQuerySlice) else {
            return []
        }

        let finalQuery = normalizedQuerySlice
        return lock.withLockUnchecked { storage -> [VectorHit] in
            let rowCount = storage.rowItemIDs.count
            guard rowCount > 0 else { return [] }
            Self.scoreRowsLocked(&storage, query: finalQuery, offset: offset, columns: length, dimension: dim)
            return storage.matrix.withUnsafeBufferPointer { matrixBuf in
                guard let matrixBase = matrixBuf.baseAddress else { return [] }
                return Self.selectTopK(
                    scores: storage.scoreBuffer,
                    rowItemIDs: storage.rowItemIDs,
                    rowCount: rowCount,
                    topK: min(topK, rowCount),
                    minSimilarity: minSimilarity,
                    isEligible: isEligible
                ) { row, dot, threshold in
                    if threshold > 0 && dot <= 0 { return nil }
                    return Self.sliceCosine(dot: dot, rowPtr: matrixBase.advanced(by: row * dim + offset), length: sliceLen)
                }
            }
        }
    }

    /// Exact cosine similarity restricted to a small caller-provided list of `itemIDs`.
    func search(queryVector: [Float], itemIDs: [Int64], topK: Int, minSimilarity: Float) -> [VectorHit] {
        guard dimension > 0, topK > 0, !itemIDs.isEmpty, !minSimilarity.isNaN, minSimilarity <= 1.0 else {
            return []
        }
        var normalizedQuery = [Float](repeating: 0, count: dimension)
        guard Self.normalize(queryVector, dimension: dimension, into: &normalizedQuery) else { return [] }
        let dim = dimension
        let length = vDSP_Length(dim)
        return searchSubset(itemIDs: itemIDs, topK: topK, minSimilarity: minSimilarity) { matrixBase, row in
            var raw: Float = 0
            normalizedQuery.withUnsafeBufferPointer { queryBuf in
                guard let queryBase = queryBuf.baseAddress else { return }
                vDSP_dotpr(matrixBase.advanced(by: row * dim), 1, queryBase, 1, &raw, length)
            }
            return raw
        }
    }

    /// Exact slice cosine similarity restricted to a small caller-provided list of `itemIDs`.
    func searchNgramSlice(
        queryVector: [Float], offset: Int, length: Int, itemIDs: [Int64], topK: Int, minSimilarity: Float
    ) -> [VectorHit] {
        guard dimension > 0, topK > 0, !itemIDs.isEmpty, length > 0, offset >= 0, offset <= dimension,
              length <= dimension - offset, queryVector.count == dimension,
              !minSimilarity.isNaN, minSimilarity <= 1.0
        else { return [] }
        var normalizedQuerySlice = [Float](repeating: 0, count: length)
        guard Self.normalizeSlice(queryVector, offset: offset, length: length, into: &normalizedQuerySlice) else {
            return []
        }
        let dim = dimension
        let sliceLen = vDSP_Length(length)
        return searchSubset(itemIDs: itemIDs, topK: topK, minSimilarity: minSimilarity) { matrixBase, row in
            let rowSlicePtr = matrixBase.advanced(by: row * dim + offset)
            var dot: Float = 0
            normalizedQuerySlice.withUnsafeBufferPointer { queryBuf in
                guard let queryBase = queryBuf.baseAddress else { return }
                vDSP_dotpr(rowSlicePtr, 1, queryBase, 1, &dot, sliceLen)
            }
            return dot.isFinite ? Self.sliceCosine(dot: dot, rowPtr: rowSlicePtr, length: sliceLen) : nil
        }
    }

    private static func scoreRowsLocked(
        _ storage: inout Storage, query: [Float], offset: Int, columns: Int, dimension: Int
    ) {
        let rowCount = storage.rowItemIDs.count
        if storage.scoreBuffer.count < rowCount {
            storage.scoreBuffer = [Float](repeating: 0, count: rowCount)
        }
        storage.matrix.withUnsafeBufferPointer { matrixBuf in
            guard let matrixBase = matrixBuf.baseAddress else { return }
            query.withUnsafeBufferPointer { queryBuf in
                guard let queryBase = queryBuf.baseAddress else { return }
                storage.scoreBuffer.withUnsafeMutableBufferPointer { scoreBuf in
                    guard let scoreBase = scoreBuf.baseAddress else { return }
                    cblas_sgemv(
                        CblasRowMajor, CblasNoTrans, rowCount, columns,
                        1.0, matrixBase.advanced(by: offset), dimension,
                        queryBase, 1, 0.0, scoreBase, 1
                    )
                }
            }
        }
    }

    @inline(__always)
    private static func sliceCosine(dot: Float, rowPtr: UnsafePointer<Float>, length: vDSP_Length) -> Float? {
        var rowSumSq: Float = 0
        vDSP_dotpr(rowPtr, 1, rowPtr, 1, &rowSumSq, length)
        guard rowSumSq.isFinite else { return nil }
        let rowNorm = rowSumSq.squareRoot()
        guard rowNorm.isFinite, rowNorm > minNorm else { return nil }
        return dot / rowNorm
    }

    private func searchSubset(
        itemIDs: [Int64],
        topK: Int,
        minSimilarity: Float,
        scoreRow: (UnsafePointer<Float>, Int) -> Float?
    ) -> [VectorHit] {
        lock.withLockUnchecked { storage -> [VectorHit] in
            var hits: [VectorHit] = []
            hits.reserveCapacity(min(topK, itemIDs.count))
            storage.matrix.withUnsafeBufferPointer { matrixBuf in
                guard let matrixBase = matrixBuf.baseAddress else { return }
                for itemID in itemIDs {
                    guard let row = storage.itemIDToRow[itemID],
                          let raw = scoreRow(matrixBase, row),
                          raw.isFinite
                    else { continue }
                    let similarity = Self.clampSimilarity(raw)
                    guard similarity >= minSimilarity else { continue }
                    hits.append(VectorHit(itemID: itemID, similarity: similarity))
                }
            }
            hits.sort { Self.isBetter($0, than: $1) }
            return hits.count > topK ? Array(hits.prefix(topK)) : hits
        }
    }

    /// Computes exact cosine similarity between two equal-length vectors using `vDSP_dotpr`.
    public static func cosineSimilarity(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        let length = vDSP_Length(a.count)
        var dot: Float = 0
        var normSqA: Float = 0
        var normSqB: Float = 0

        a.withUnsafeBufferPointer { bufA in
            b.withUnsafeBufferPointer { bufB in
                guard let ptrA = bufA.baseAddress, let ptrB = bufB.baseAddress else { return }
                vDSP_dotpr(ptrA, 1, ptrB, 1, &dot, length)
                vDSP_dotpr(ptrA, 1, ptrA, 1, &normSqA, length)
                vDSP_dotpr(ptrB, 1, ptrB, 1, &normSqB, length)
            }
        }

        guard dot.isFinite, normSqA.isFinite, normSqB.isFinite else { return 0 }
        let denom = normSqA.squareRoot() * normSqB.squareRoot()
        guard denom.isFinite, denom > minNorm else { return 0 }
        let similarity = dot / denom
        guard similarity.isFinite else { return 0 }
        return clampSimilarity(similarity)
    }

    // MARK: - Private Helpers

    @inline(__always)
    private static func clampSimilarity(_ value: Float) -> Float {
        if value > 1.0 { return 1.0 }
        if value < -1.0 { return -1.0 }
        return value
    }

    static func normalizedVector(_ source: [Float], expectedDimension: Int) -> [Float]? {
        guard expectedDimension > 0, source.count == expectedDimension else { return nil }
        var destination = [Float](repeating: 0, count: expectedDimension)
        return normalize(source, dimension: expectedDimension, into: &destination) ? destination : nil
    }

    private static func normalize(
        _ source: [Float],
        dimension: Int,
        into destination: inout [Float]
    ) -> Bool {
        guard source.count == dimension, destination.count == dimension else { return false }
        return normalizeSlice(source, offset: 0, length: dimension, into: &destination)
    }

    /// Overflow-safe maxAbs-scaled L2 normalization of `source[offset..<offset+length]`.
    private static func normalizeSlice(
        _ source: [Float],
        offset: Int,
        length: Int,
        into destination: inout [Float]
    ) -> Bool {
        guard length > 0,
              offset >= 0,
              offset <= source.count,
              length <= source.count - offset,
              destination.count == length
        else { return false }

        return source.withUnsafeBufferPointer { srcBuf in
            destination.withUnsafeMutableBufferPointer { dstBuf in
                guard let srcBase = srcBuf.baseAddress?.advanced(by: offset),
                      let dstBase = dstBuf.baseAddress
                else { return false }

                var maxAbs: Double = 0
                for i in 0..<length {
                    let value = srcBase[i]
                    guard value.isFinite else { return false }
                    let absVal = abs(Double(value))
                    if absVal > maxAbs { maxAbs = absVal }
                }
                guard maxAbs.isFinite, maxAbs > Double(minNorm) else { return false }

                let invMax = 1.0 / maxAbs
                var sumSq: Double = 0
                for i in 0..<length {
                    let scaled = Double(srcBase[i]) * invMax
                    sumSq += scaled * scaled
                }
                guard sumSq.isFinite else { return false }
                let norm = sumSq.squareRoot() * maxAbs
                guard norm.isFinite, norm > Double(minNorm) else { return false }

                let invNorm = 1.0 / norm
                for i in 0..<length {
                    let v = Float(Double(srcBase[i]) * invNorm)
                    guard v.isFinite else { return false }
                    dstBase[i] = v
                }
                return true
            }
        }
    }

    @inline(__always)
    private static func writeRow(
        _ source: [Float],
        sourceOffset: Int = 0,
        into matrix: inout [Float],
        row: Int,
        dimension: Int
    ) {
        let dstOffset = row * dimension
        source.withUnsafeBufferPointer { srcBuf in
            matrix.withUnsafeMutableBufferPointer { dstBuf in
                guard let srcBase = srcBuf.baseAddress, let dstBase = dstBuf.baseAddress else {
                    return
                }
                dstBase.advanced(by: dstOffset)
                    .update(from: srcBase.advanced(by: sourceOffset), count: dimension)
            }
        }
    }

    private static func upsertNormalizedLocked(
        itemID: Int64,
        normalized: [Float],
        offset: Int,
        dimension: Int,
        storage: inout Storage
    ) {
        if let existingRow = storage.itemIDToRow[itemID] {
            writeRow(
                normalized,
                sourceOffset: offset,
                into: &storage.matrix,
                row: existingRow,
                dimension: dimension
            )
            return
        }

        let newRow = storage.rowItemIDs.count
        storage.rowItemIDs.append(itemID)
        storage.itemIDToRow[itemID] = newRow
        storage.matrix.append(contentsOf: normalized[offset..<(offset + dimension)])
    }

    private static func removeLocked(itemID: Int64, dimension: Int, storage: inout Storage) {
        guard let rowIndex = storage.itemIDToRow.removeValue(forKey: itemID) else {
            return
        }

        let lastRowIndex = storage.rowItemIDs.count - 1
        if rowIndex != lastRowIndex {
            let lastItemID = storage.rowItemIDs[lastRowIndex]
            let dstOffset = rowIndex * dimension
            let srcOffset = lastRowIndex * dimension

            storage.matrix.withUnsafeMutableBufferPointer { buf in
                guard let base = buf.baseAddress else { return }
                base.advanced(by: dstOffset)
                    .update(from: base.advanced(by: srcOffset), count: dimension)
            }

            storage.rowItemIDs[rowIndex] = lastItemID
            storage.itemIDToRow[lastItemID] = rowIndex
        }

        storage.rowItemIDs.removeLast()
        storage.matrix.removeLast(dimension)
    }

    private static func compactIfNeededLocked(
        _ storage: inout Storage,
        dimension: Int,
        forceScoreBufferCheck: Bool = false
    ) {
        let rowCount = storage.rowItemIDs.count
        if forceScoreBufferCheck {
            if storage.scoreBuffer.capacity > max(1024, rowCount * 2) {
                storage.scoreBuffer = rowCount > 0 ? [Float](repeating: 0, count: rowCount) : []
            }
            return
        }

        let rowCapacity = storage.rowItemIDs.capacity
        guard rowCapacity > 4096, rowCount * 4 < rowCapacity else {
            return
        }

        let targetRows = max(1024, rowCount * 2)

        var newMatrix: [Float] = []
        newMatrix.reserveCapacity(targetRows * dimension)
        newMatrix.append(contentsOf: storage.matrix)
        storage.matrix = newMatrix

        var newRowItemIDs: [Int64] = []
        newRowItemIDs.reserveCapacity(targetRows)
        newRowItemIDs.append(contentsOf: storage.rowItemIDs)
        storage.rowItemIDs = newRowItemIDs

        var newItemIDToRow = Dictionary<Int64, Int>(minimumCapacity: targetRows)
        for (id, row) in storage.itemIDToRow {
            newItemIDToRow[id] = row
        }
        storage.itemIDToRow = newItemIDToRow

        if storage.scoreBuffer.capacity > targetRows {
            var newScoreBuffer: [Float] = []
            newScoreBuffer.reserveCapacity(targetRows)
            if rowCount > 0 {
                newScoreBuffer.append(contentsOf: repeatElement(Float(0), count: rowCount))
            }
            storage.scoreBuffer = newScoreBuffer
        }
    }

    /// O(N log K) min-heap selection returning eligible hits with clamped `similarity >= minSimilarity`, sorted desc.
    private static func selectTopK(
        scores: [Float],
        rowItemIDs: [Int64],
        rowCount: Int,
        topK: Int,
        minSimilarity: Float,
        isEligible: (Int64) -> Bool,
        transform: ((Int, Float, Float) -> Float?)? = nil
    ) -> [VectorHit] {
        var heap: [VectorHit] = []
        heap.reserveCapacity(topK)
        var threshold = minSimilarity <= -1.0 ? -Float.greatestFiniteMagnitude : minSimilarity

        scores.withUnsafeBufferPointer { scoreBuf in
            rowItemIDs.withUnsafeBufferPointer { idBuf in
                guard let scorePtr = scoreBuf.baseAddress, let idPtr = idBuf.baseAddress else {
                    return
                }

                for row in 0..<rowCount {
                    let score = scorePtr[row]
                    guard score.isFinite else { continue }
                    let raw: Float
                    if let transform {
                        guard let transformed = transform(row, score, threshold), transformed.isFinite else {
                            continue
                        }
                        raw = transformed
                    } else {
                        raw = score
                    }

                    // Clamp BEFORE threshold and heap tie-break comparisons so opposite vectors
                    // with tiny float rounding (< -1.0) tie cleanly at -1.0.
                    let similarity = clampSimilarity(raw)
                    guard similarity >= minSimilarity, similarity >= threshold else { continue }

                    let itemID = idPtr[row]
                    let candidate = VectorHit(itemID: itemID, similarity: similarity)

                    if heap.count < topK {
                        guard isEligible(itemID) else { continue }
                        heap.append(candidate)
                        siftUp(&heap, from: heap.count - 1)
                        if heap.count == topK {
                            threshold = heap[0].similarity
                        }
                    } else if isBetter(candidate, than: heap[0]) {
                        guard isEligible(itemID) else { continue }
                        heap[0] = candidate
                        siftDown(&heap, from: 0)
                        threshold = heap[0].similarity
                    }
                }
            }
        }

        heap.sort { isBetter($0, than: $1) }
        return heap
    }

    /// Returns `true` if `lhs` ranks ahead of `rhs` (higher similarity, tie-broken by lower itemID).
    @inline(__always)
    private static func isBetter(_ lhs: VectorHit, than rhs: VectorHit) -> Bool {
        if lhs.similarity != rhs.similarity {
            return lhs.similarity > rhs.similarity
        }
        return lhs.itemID < rhs.itemID
    }

    /// Min-heap ordered by worst element at index 0 (`isBetter(parent, than: child)` is false).
    @inline(__always)
    private static func siftUp(_ heap: inout [VectorHit], from index: Int) {
        var child = index
        while child > 0 {
            let parent = (child - 1) >> 1
            if isBetter(heap[parent], than: heap[child]) {
                heap.swapAt(child, parent)
                child = parent
            } else {
                break
            }
        }
    }

    @inline(__always)
    private static func siftDown(_ heap: inout [VectorHit], from index: Int) {
        let count = heap.count
        var parent = index
        while true {
            let left = (parent << 1) + 1
            if left >= count { break }

            let right = left + 1
            var worst = left
            if right < count, isBetter(heap[left], than: heap[right]) {
                worst = right
            }

            if isBetter(heap[parent], than: heap[worst]) {
                heap.swapAt(parent, worst)
                parent = worst
            } else {
                break
            }
        }
    }
}
