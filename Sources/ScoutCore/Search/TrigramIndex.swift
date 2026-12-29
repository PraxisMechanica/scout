import Foundation
import os

public final class TrigramIndex: @unchecked Sendable {
    public struct Candidate: Sendable, Hashable {
        public let slot: Int32
        public let item: IndexedItem
        public let trigramHits: Int
        public let passedCharMask: Bool

        public init(
            slot: Int32,
            item: IndexedItem,
            trigramHits: Int,
            passedCharMask: Bool
        ) {
            self.slot = slot
            self.item = item
            self.trigramHits = trigramHits
            self.passedCharMask = passedCharMask
        }
    }

    private static let appKind: UInt8 = 0
    private static let folderKind: UInt8 = 1
    private static let fileKind: UInt8 = 2
    private static let systemSettingKind: UInt8 = 3
    private static let deletedKind: UInt8 = 255

    private struct RankedSlot {
        let slot: Int32
        let trigramHits: Int
        let passedNameCharMask: Bool
        let isApp: Bool
        let passedCharMask: Bool
        let nameLength: UInt16

        /// Returns `true` if `self` ranks strictly higher (better) than `other`.
        @inline(__always)
        func isBetter(than other: RankedSlot) -> Bool {
            if trigramHits != other.trigramHits {
                return trigramHits > other.trigramHits
            }
            if passedNameCharMask != other.passedNameCharMask {
                return passedNameCharMask
            }
            if isApp != other.isApp {
                return isApp
            }
            if passedCharMask != other.passedCharMask {
                return passedCharMask
            }
            if nameLength != other.nameLength {
                return nameLength < other.nameLength
            }
            return slot < other.slot
        }
    }

    /// Fixed-capacity min-heap ordered so the lowest-ranked retained candidate sits at index 0.
    private struct TopKBuffer {
        private let limit: Int
        private var heap: [RankedSlot] = []

        init(limit: Int) {
            self.limit = limit
            self.heap.reserveCapacity(min(limit, 1024))
        }

        mutating func insert(_ entry: RankedSlot) {
            if heap.count < limit {
                heap.append(entry)
                siftUp(from: heap.count - 1)
                return
            }
            if entry.isBetter(than: heap[0]) {
                heap[0] = entry
                siftDown(from: 0)
            }
        }

        mutating func sortedDescending() -> [RankedSlot] {
            heap.sort { $0.isBetter(than: $1) }
            return heap
        }

        private mutating func siftUp(from startIndex: Int) {
            var child = startIndex
            while child > 0 {
                let parent = (child - 1) / 2
                // Keep the worst element at the root.
                if heap[parent].isBetter(than: heap[child]) {
                    heap.swapAt(parent, child)
                    child = parent
                } else {
                    break
                }
            }
        }

        private mutating func siftDown(from startIndex: Int) {
            var parent = startIndex
            let count = heap.count
            while true {
                let left = parent * 2 + 1
                if left >= count { break }
                let right = left + 1
                var worst = left
                if right < count && heap[left].isBetter(than: heap[right]) {
                    worst = right
                }
                if heap[parent].isBetter(than: heap[worst]) {
                    heap.swapAt(parent, worst)
                    parent = worst
                } else {
                    break
                }
            }
        }
    }

    struct StemMatchTerm: Sendable {
        let normalized: String
        let components: [String]
        let subTokens: [String]
        let hasDigits: Bool
        let hasSeparators: Bool
        let isPureNumeric: Bool
        let isASCII: Bool
        let asciiBytes: [UInt8]
        let chars: [Character]
        let asciiLetterMask: UInt64
        let isEastAsianShort: Bool
        let requiresNonASCII: Bool
        let maxTokenEditDistance: Int

        init(rawTerm: String, hasDigits: Bool, hasSeparators: Bool) {
            let normalized = PathTokenizer.normalizeForStemMatch(rawTerm)
            self.normalized = normalized
            self.components = PathTokenizer.splitStemComponents(normalized)
            self.hasDigits = hasDigits
            self.hasSeparators = hasSeparators
            self.isPureNumeric = hasDigits
                && !hasSeparators
                && !normalized.isEmpty
                && normalized.unicodeScalars.allSatisfy { $0.properties.numericType != nil }
            self.subTokens = (hasDigits && !hasSeparators && !isPureNumeric)
                ? PathTokenizer.tokenize(normalized)
                : []

            let ascii = normalized.utf8.allSatisfy { $0 < 0x80 }
            self.isASCII = ascii
            if ascii {
                let bytes = Array(normalized.utf8)
                self.asciiBytes = bytes
                self.chars = []
                self.asciiLetterMask = StemProfile.computeASCIIMask(bytes)
                self.isEastAsianShort = false
                self.requiresNonASCII = false
                self.maxTokenEditDistance = bytes.count >= 8 ? 2 : 1
            } else {
                let chars = Array(normalized)
                self.asciiBytes = []
                self.chars = chars
                self.asciiLetterMask = StemProfile.computeFoldedASCIIMask(normalized)
                let hasEA = normalized.unicodeScalars.contains(where: PathTokenizer.isEastAsianWordScalar)
                let hasNonLatin = hasEA || normalized.unicodeScalars.contains { $0.value >= 0x0370 }
                self.isEastAsianShort = !hasDigits && !hasSeparators && chars.count <= 3 && hasEA
                self.requiresNonASCII = !hasDigits && !hasSeparators && (isEastAsianShort || hasNonLatin)
                self.maxTokenEditDistance = chars.count >= 8 ? 2 : 1
            }
        }
    }

    struct StemProfile: Sendable {
        let normalizedStem: String
        let stemBytes: [UInt8]
        let components: [String]
        let tokens: [String]
        let tokenBytes: [[UInt8]]
        let tokenASCIIMasks: [UInt64]
        let tokenHasDigitOrNonASCII: [Bool]
        let stemASCIIMask: UInt64
        let hasEligibleAlphabeticStem: Bool
        let isASCII: Bool

        static let empty = StemProfile(
            normalizedStem: "", stemBytes: [], components: [], tokens: [],
            tokenBytes: [], tokenASCIIMasks: [], tokenHasDigitOrNonASCII: [],
            stemASCIIMask: 0, hasEligibleAlphabeticStem: false, isASCII: true
        )

        static func make(for item: IndexedItem) -> StemProfile {
            let stem = PathTokenizer.filenameStem(name: item.name, kind: item.kind, ext: item.ext)
            let normalized = PathTokenizer.normalizeForStemMatch(stem)
            let components = PathTokenizer.splitStemComponents(normalized)
            let tokens = PathTokenizer.tokenize(stem)
            let isASCII = normalized.utf8.allSatisfy { $0 < 0x80 }
            let stemBytes = isASCII ? Array(normalized.utf8) : []
            let stemMask = isASCII
                ? Self.computeASCIIMask(stemBytes)
                : Self.computeFoldedASCIIMask(normalized)

            var tokenBytes: [[UInt8]] = []
            var tokenMasks: [UInt64] = []
            var tokenFlags: [Bool] = []
            tokenBytes.reserveCapacity(tokens.count)
            tokenMasks.reserveCapacity(tokens.count)
            tokenFlags.reserveCapacity(tokens.count)

            for token in tokens {
                let isTokASCII = token.utf8.allSatisfy { $0 < 0x80 }
                if isTokASCII {
                    let bytes = Array(token.utf8)
                    tokenBytes.append(bytes)
                    tokenMasks.append(Self.computeASCIIMask(bytes))
                    tokenFlags.append(bytes.contains { $0 >= 0x30 && $0 <= 0x39 })
                } else {
                    tokenBytes.append([])
                    tokenMasks.append(Self.computeFoldedASCIIMask(token))
                    tokenFlags.append(true)
                }
            }

            return StemProfile(
                normalizedStem: normalized, stemBytes: stemBytes, components: components,
                tokens: tokens, tokenBytes: tokenBytes, tokenASCIIMasks: tokenMasks,
                tokenHasDigitOrNonASCII: tokenFlags, stemASCIIMask: stemMask,
                hasEligibleAlphabeticStem: PathTokenizer.hasAlphabeticWordToken(stem),
                isASCII: isASCII
            )
        }

        static func computeASCIIMask<S: Sequence>(_ bytes: S) -> UInt64 where S.Element == UInt8 {
            var mask: UInt64 = 0
            for byte in bytes {
                if byte >= 0x61 && byte <= 0x7A {
                    mask |= UInt64(1) << UInt64(byte - 0x61)
                } else if byte >= 0x30 && byte <= 0x39 {
                    mask |= UInt64(1) << UInt64(26 + (byte - 0x30))
                }
            }
            return mask
        }

        /// Folds Latin diacritics (e.g. `ü -> u`, `é -> e`) into the 64-bit ASCII mask.
        static func computeFoldedASCIIMask(_ text: String) -> UInt64 {
            var mask: UInt64 = 0
            for scalar in text.decomposedStringWithCanonicalMapping.unicodeScalars {
                if scalar.properties.generalCategory == .nonspacingMark { continue }
                let v = scalar.value
                if v >= 0x61 && v <= 0x7A {
                    mask |= UInt64(1) << UInt64(v - 0x61)
                } else if v >= 0x41 && v <= 0x5A {
                    mask |= UInt64(1) << UInt64(v - 0x41)
                } else if v >= 0x30 && v <= 0x39 {
                    mask |= UInt64(1) << UInt64(26 + (v - 0x30))
                }
            }
            return mask
        }

        func matches(_ term: StemMatchTerm) -> Bool {
            if term.hasSeparators {
                if term.isASCII {
                    if (stemASCIIMask & term.asciiLetterMask) != term.asciiLetterMask { return false }
                    if isASCII && stemBytes.count < term.asciiBytes.count { return false }
                }
                return PathTokenizer.containsContiguous(term.components, in: components)
            }

            if term.hasDigits {
                if term.isASCII && (stemASCIIMask & term.asciiLetterMask) != term.asciiLetterMask {
                    return false
                }
                if components.contains(term.normalized) { return true }
                return !term.isPureNumeric
                    && !term.subTokens.isEmpty
                    && PathTokenizer.containsContiguous(term.subTokens, in: tokens)
            }

            if term.isEastAsianShort {
                return !isASCII && normalizedStem.contains(term.normalized)
            }

            let termLength = term.isASCII ? term.asciiBytes.count : term.chars.count
            if termLength <= 3 {
                if term.requiresNonASCII && isASCII { return false }
                return components.contains(term.normalized) || tokens.contains(term.normalized)
            }

            let maxDist = term.maxTokenEditDistance
            if term.requiresNonASCII && isASCII { return false }
            let qMask = term.asciiLetterMask
            if qMask != 0 && (qMask & ~stemASCIIMask).nonzeroBitCount > maxDist {
                return false
            }

            if term.isASCII {
                let qBytes = term.asciiBytes
                if isASCII ? Self.asciiContains(qBytes, in: stemBytes)
                           : (qBytes.count <= normalizedStem.utf8.count && normalizedStem.contains(term.normalized))
                {
                    return true
                }
                return matchesFuzzy(qBytes, qMask: qMask, maxDist: maxDist, symmetricMask: true, skipDigitOrNonASCII: true) { tokenBytes[$0] }
            }

            // Non-ASCII longer word term (e.g. Müller, café): stem mask already filtered mismatches.
            if normalizedStem.contains(term.normalized) { return true }
            return matchesFuzzy(term.chars, qMask: qMask, maxDist: maxDist, symmetricMask: false, skipDigitOrNonASCII: false) { Array(tokens[$0]) }
        }

        private func matchesFuzzy<T: Equatable>(
            _ query: [T],
            qMask: UInt64,
            maxDist: Int,
            symmetricMask: Bool,
            skipDigitOrNonASCII: Bool,
            elementsAt: (Int) -> [T]
        ) -> Bool {
            @inline(__always)
            func maskOK(_ candidateMask: UInt64, _ limit: Int) -> Bool {
                if qMask != 0 && (qMask & ~candidateMask).nonzeroBitCount > limit { return false }
                return !symmetricMask || (candidateMask & ~qMask).nonzeroBitCount <= limit
            }
            let qLen = query.count
            for i in tokens.indices where !skipDigitOrNonASCII || !tokenHasDigitOrNonASCII[i] {
                guard maskOK(tokenASCIIMasks[i], maxDist) else { continue }
                let tok = elementsAt(i)
                if abs(tok.count - qLen) <= maxDist, Self.boundedDL(query, first: tok, second: [], maxDistance: maxDist) != nil {
                    return true
                }
            }
            guard tokens.count >= 2 else { return false }
            for i in 0..<(tokens.count - 1) where !skipDigitOrNonASCII || (!tokenHasDigitOrNonASCII[i] && !tokenHasDigitOrNonASCII[i + 1]) {
                guard maskOK(tokenASCIIMasks[i] | tokenASCIIMasks[i + 1], 1) else { continue }
                let a = elementsAt(i), b = elementsAt(i + 1)
                if abs(a.count + b.count - qLen) <= 1, Self.boundedDL(query, first: a, second: b, maxDistance: 1) != nil {
                    return true
                }
            }
            return false
        }

        @inline(__always)
        private static func asciiContains(_ needle: [UInt8], in haystack: [UInt8]) -> Bool {
            let m = needle.count, n = haystack.count
            guard m > 0, m <= n else { return false }
            let first = needle[0]
            for i in 0...(n - m) where haystack[i] == first {
                var matched = true
                for j in 1..<m where haystack[i + j] != needle[j] {
                    matched = false
                    break
                }
                if matched { return true }
            }
            return false
        }

        private static func boundedDL<T: Equatable>(
            _ a: [T],
            first: [T],
            second: [T],
            maxDistance: Int
        ) -> Int? {
            let m = a.count, firstCount = first.count, n = firstCount + second.count
            if abs(m - n) > maxDistance { return nil }
            if m == 0 { return n <= maxDistance ? n : nil }
            if n == 0 { return m <= maxDistance ? m : nil }

            @inline(__always)
            func bAt(_ idx: Int) -> T { idx < firstCount ? first[idx] : second[idx - firstCount] }

            let stride = n + 1
            return withUnsafeTemporaryAllocation(of: Int.self, capacity: stride * 3) { storage in
                guard let base = storage.baseAddress else { return nil }
                var prev2 = base
                var prev = base.advanced(by: stride)
                var curr = base.advanced(by: stride * 2)
                for j in 0...n {
                    prev2[j] = maxDistance + 1
                    prev[j] = j
                }
                for i in 1...m {
                    curr[0] = i
                    var rowMin = i
                    let ai = a[i - 1]
                    for j in 1...n {
                        let bj = bAt(j - 1)
                        var best = min(prev[j] + 1, min(curr[j - 1] + 1, prev[j - 1] + (ai == bj ? 0 : 1)))
                        if i > 1 && j > 1 && ai == bAt(j - 2) && a[i - 2] == bj {
                            best = min(best, prev2[j - 2] + 1)
                        }
                        curr[j] = best
                        if best < rowMin { rowMin = best }
                    }
                    if rowMin > maxDistance { return nil }
                    let tmp = prev2; prev2 = prev; prev = curr; curr = tmp
                }
                return prev[n] <= maxDistance ? prev[n] : nil
            }
        }
    }

    private struct State: Sendable {
        var items: [IndexedItem?] = []
        var charMasks: [UInt64] = []
        var nameCharMasks: [UInt64] = []
        var nameLengths: [UInt16] = []
        var kinds: [UInt8] = []
        var stemProfiles: [StemProfile] = []
        var pathToSlot: [String: Int32] = [:]
        var idToSlot: [Int64: Int32] = [:]
        var freeSlots: [Int32] = []
        var postings: [UInt32: [Int32]] = [:]
        var activeCount: Int = 0

        // Reusable epoch-stamped scratch buffers for O(1) candidate hit counting.
        var hitCounts: [UInt16] = []
        var hitEpochs: [UInt32] = []
        var selectedEpochs: [UInt32] = []
        var currentEpoch: UInt32 = 0
        var touchedSlots: [Int32] = []

        mutating func nextEpoch() -> UInt32 {
            if currentEpoch == UInt32.max {
                for i in hitEpochs.indices {
                    hitEpochs[i] = 0
                }
                for i in selectedEpochs.indices {
                    selectedEpochs[i] = 0
                }
                currentEpoch = 1
            } else {
                currentEpoch += 1
            }
            return currentEpoch
        }

        mutating func ensureScratchCapacity(for slotCount: Int) {
            if hitCounts.count < slotCount {
                let extra = slotCount - hitCounts.count
                hitCounts.append(contentsOf: repeatElement(0, count: extra))
                hitEpochs.append(contentsOf: repeatElement(0, count: extra))
                selectedEpochs.append(contentsOf: repeatElement(0, count: extra))
            }
        }
    }

    private let lock: OSAllocatedUnfairLock<State>

    public init() {
        self.lock = OSAllocatedUnfairLock(initialState: State())
    }

    public var count: Int {
        lock.withLock { $0.activeCount }
    }

    public func rebuild(items newItems: [IndexedItem]) {
        lock.withLock { state in
            let capacity = newItems.count
            state.items.removeAll(keepingCapacity: true)
            state.items.reserveCapacity(capacity)
            state.charMasks.removeAll(keepingCapacity: true)
            state.charMasks.reserveCapacity(capacity)
            state.nameCharMasks.removeAll(keepingCapacity: true)
            state.nameCharMasks.reserveCapacity(capacity)
            state.nameLengths.removeAll(keepingCapacity: true)
            state.nameLengths.reserveCapacity(capacity)
            state.kinds.removeAll(keepingCapacity: true)
            state.kinds.reserveCapacity(capacity)
            state.stemProfiles.removeAll(keepingCapacity: true)
            state.stemProfiles.reserveCapacity(capacity)
            state.pathToSlot.removeAll(keepingCapacity: true)
            state.pathToSlot.reserveCapacity(capacity)
            state.idToSlot.removeAll(keepingCapacity: true)
            state.idToSlot.reserveCapacity(capacity)
            state.freeSlots.removeAll(keepingCapacity: true)
            state.postings.removeAll(keepingCapacity: true)
            state.activeCount = 0

            state.hitCounts.removeAll(keepingCapacity: true)
            state.hitEpochs.removeAll(keepingCapacity: true)
            state.selectedEpochs.removeAll(keepingCapacity: true)
            state.touchedSlots.removeAll(keepingCapacity: true)
            state.currentEpoch = 0

            var seenTrigrams = Set<UInt32>()

            for item in newItems {
                if let existingSlot = state.pathToSlot[item.path] {
                    Self.replaceItem(item, atSlot: existingSlot, in: &state)
                    continue
                }

                let slot = Int32(state.items.count)
                state.items.append(item)
                state.charMasks.append(item.charMask)
                state.nameCharMasks.append(PathTokenizer.charMask(for: item.lowercaseName))
                state.nameLengths.append(Self.encodeNameLength(item.lowercaseName))
                state.kinds.append(Self.encodeKind(item.kind))
                state.stemProfiles.append(StemProfile.make(for: item))
                state.pathToSlot[item.path] = slot
                state.idToSlot[item.id] = slot
                state.activeCount += 1

                Self.collectTrigrams(for: item, into: &seenTrigrams)
                for trigram in seenTrigrams {
                    state.postings[trigram, default: []].append(slot)
                }
            }

            state.ensureScratchCapacity(for: state.items.count)
        }
    }

    @discardableResult
    public func upsert(item: IndexedItem) -> Int32 {
        lock.withLock { state in
            if let existingSlot = state.pathToSlot[item.path] {
                Self.replaceItem(item, atSlot: existingSlot, in: &state)
                return existingSlot
            }

            let slot: Int32
            if let reusedSlot = state.freeSlots.popLast() {
                slot = reusedSlot
                let idx = Int(slot)
                state.items[idx] = item
                state.charMasks[idx] = item.charMask
                state.nameCharMasks[idx] = PathTokenizer.charMask(for: item.lowercaseName)
                state.nameLengths[idx] = Self.encodeNameLength(item.lowercaseName)
                state.kinds[idx] = Self.encodeKind(item.kind)
                state.stemProfiles[idx] = StemProfile.make(for: item)
            } else {
                slot = Int32(state.items.count)
                state.items.append(item)
                state.charMasks.append(item.charMask)
                state.nameCharMasks.append(PathTokenizer.charMask(for: item.lowercaseName))
                state.nameLengths.append(Self.encodeNameLength(item.lowercaseName))
                state.kinds.append(Self.encodeKind(item.kind))
                state.stemProfiles.append(StemProfile.make(for: item))
                state.hitCounts.append(0)
                state.hitEpochs.append(0)
                state.selectedEpochs.append(0)
            }

            state.pathToSlot[item.path] = slot
            state.idToSlot[item.id] = slot
            state.activeCount += 1

            let trigrams = Self.extractTrigrams(for: item)
            for trigram in trigrams {
                state.postings[trigram, default: []].append(slot)
            }

            return slot
        }
    }

    public func remove(path: String) {
        lock.withLock { state in
            guard let slot = state.pathToSlot.removeValue(forKey: path) else { return }
            let idx = Int(slot)
            guard let oldItem = state.items[idx] else { return }

            let oldTrigrams = Self.extractTrigrams(for: oldItem)
            for trigram in oldTrigrams {
                Self.removeSlot(slot, forTrigram: trigram, in: &state.postings)
            }

            state.items[idx] = nil
            state.charMasks[idx] = 0
            state.nameCharMasks[idx] = 0
            state.nameLengths[idx] = 0
            state.kinds[idx] = Self.deletedKind
            state.stemProfiles[idx] = .empty

            if state.idToSlot[oldItem.id] == slot {
                state.idToSlot.removeValue(forKey: oldItem.id)
            }

            state.freeSlots.append(slot)
            state.activeCount -= 1
        }
    }

    public func item(atSlot slot: Int32) -> IndexedItem? {
        lock.withLock { state in
            guard slot >= 0, let idx = Int(exactly: slot), idx < state.items.count else {
                return nil
            }
            return state.items[idx]
        }
    }

    public func slot(forItemID id: Int64) -> Int32? {
        lock.withLock { state in
            state.idToSlot[id]
        }
    }

    public func item(forID id: Int64) -> IndexedItem? {
        lock.withLock { state in
            guard let slot = state.idToSlot[id],
                  slot >= 0,
                  let idx = Int(exactly: slot),
                  idx < state.items.count
            else {
                return nil
            }
            return state.items[idx]
        }
    }

    public func items(forIDs ids: [Int64]) -> [Int64: IndexedItem] {
        guard !ids.isEmpty else { return [:] }
        return lock.withLock { state in
            var result: [Int64: IndexedItem] = [:]
            result.reserveCapacity(ids.count)
            for id in ids {
                guard let slot = state.idToSlot[id],
                      slot >= 0,
                      let idx = Int(exactly: slot),
                      idx < state.items.count,
                      let item = state.items[idx]
                else {
                    continue
                }
                result[id] = item
            }
            return result
        }
    }

    public func items(forPaths paths: [String]) -> [String: IndexedItem] {
        guard !paths.isEmpty else { return [:] }
        return lock.withLock { state in
            var result: [String: IndexedItem] = [:]
            result.reserveCapacity(paths.count)
            for path in paths {
                guard let slot = state.pathToSlot[path],
                      slot >= 0,
                      let idx = Int(exactly: slot),
                      idx < state.items.count,
                      let item = state.items[idx]
                else { continue }
                result[path] = item
            }
            return result
        }
    }

    private static func isEligible(
        _ profile: StemProfile,
        requiredOOVTerms: [StemMatchTerm],
        requireAlphabeticStem: Bool
    ) -> Bool {
        if requireAlphabeticStem && !profile.hasEligibleAlphabeticStem { return false }
        for term in requiredOOVTerms where !profile.matches(term) { return false }
        return true
    }

    func eligibleItemIDs(
        requiredOOVTerms: [StemMatchTerm],
        requireAlphabeticStem: Bool,
        kindFilter: ItemKind?,
        limit: Int
    ) -> [Int64]? {
        let encodedFilter = kindFilter.map(Self.encodeKind)
        return lock.withLock { state in
            var result: [Int64] = []
            result.reserveCapacity(min(limit, 64))
            for idx in state.kinds.indices {
                let kind = state.kinds[idx]
                if kind == Self.deletedKind { continue }
                if let encodedFilter, kind != encodedFilter { continue }
                guard Self.isEligible(
                    state.stemProfiles[idx],
                    requiredOOVTerms: requiredOOVTerms,
                    requireAlphabeticStem: requireAlphabeticStem
                ), let item = state.items[idx] else { continue }
                result.append(item.id)
                if result.count > limit { return nil }
            }
            return result
        }
    }

    func withStemEligibility<T>(
        requiredOOVTerms: [StemMatchTerm],
        requireAlphabeticStem: Bool,
        kindFilter: ItemKind?,
        _ body: ((Int64) -> Bool) -> T
    ) -> T {
        let encodedFilter = kindFilter.map(Self.encodeKind)
        return lock.withLockUnchecked { state in
            body { itemID in
                guard let slot = state.idToSlot[itemID],
                      slot >= 0,
                      let idx = Int(exactly: slot),
                      idx < state.kinds.count
                else { return false }
                let kind = state.kinds[idx]
                if kind == Self.deletedKind { return false }
                if let encodedFilter, kind != encodedFilter { return false }
                return Self.isEligible(
                    state.stemProfiles[idx],
                    requiredOOVTerms: requiredOOVTerms,
                    requireAlphabeticStem: requireAlphabeticStem
                )
            }
        }
    }
    public func allActiveItems() -> [IndexedItem] {
        lock.withLock { state in
            var result: [IndexedItem] = []
            result.reserveCapacity(state.activeCount)
            for item in state.items {
                if let item {
                    result.append(item)
                }
            }
            return result
        }
    }

    public func candidates(for query: ParsedQuery, maxCandidates: Int = 600) -> [Candidate] {
        guard maxCandidates > 0 else { return [] }

        return lock.withLock { state in
            guard state.activeCount > 0 else { return [] }

            let filterKind: UInt8? = query.kindFilter.map(Self.encodeKind)

            if query.lowercase.isEmpty {
                return Self.emptyQueryCandidates(
                    in: state,
                    filterKind: filterKind,
                    maxCandidates: maxCandidates
                )
            }

            state.ensureScratchCapacity(for: state.items.count)
            let epoch = state.nextEpoch()
            state.touchedSlots.removeAll(keepingCapacity: true)

            let queryMask = query.charMask
            var topK = TopKBuffer(limit: maxCandidates)
            let strongThreshold = max(1, query.trigrams.count / 2)
            var strongStage1Count = 0

            // Stage 1: Trigram inverted index lookup with relaxed quorum for typo tolerance.
            if !query.trigrams.isEmpty {
                let stopThreshold = state.activeCount / 2
                var hasSelectivePosting = false

                if state.activeCount >= 16 {
                    for trigram in query.trigrams {
                        if let list = state.postings[trigram], list.count <= stopThreshold {
                            hasSelectivePosting = true
                            break
                        }
                    }
                }

                var usedTrigramCount = 0
                for trigram in query.trigrams {
                    guard let list = state.postings[trigram] else { continue }
                    if hasSelectivePosting && list.count > stopThreshold {
                        continue
                    }
                    usedTrigramCount += 1

                    for slot in list {
                        let idx = Int(slot)
                        let kind = state.kinds[idx]
                        guard kind != Self.deletedKind else { continue }
                        if let filterKind, kind != filterKind { continue }

                        if state.hitEpochs[idx] != epoch {
                            state.hitEpochs[idx] = epoch
                            state.hitCounts[idx] = 1
                            state.touchedSlots.append(slot)
                        } else if state.hitCounts[idx] < UInt16.max {
                            state.hitCounts[idx] += 1
                        }
                    }
                }

                if usedTrigramCount > 0 {
                    let baseQuorum = max(1, (query.trigrams.count + 1) / 3)
                    let quorum = min(usedTrigramCount, baseQuorum)

                    for slot in state.touchedSlots {
                        let idx = Int(slot)
                        let hits = Int(state.hitCounts[idx])
                        guard hits >= quorum else { continue }
                        let kind = state.kinds[idx]
                        guard kind != Self.deletedKind else { continue }

                        state.selectedEpochs[idx] = epoch
                        if hits >= strongThreshold {
                            strongStage1Count += 1
                        }
                        let passedMask = queryMask != 0 && (state.charMasks[idx] & queryMask) == queryMask
                        let passedNameMask = queryMask != 0 && (state.nameCharMasks[idx] & queryMask) == queryMask
                        let entry = RankedSlot(
                            slot: slot,
                            trigramHits: hits,
                            passedNameCharMask: passedNameMask,
                            isApp: kind == Self.appKind,
                            passedCharMask: passedMask,
                            nameLength: state.nameLengths[idx]
                        )
                        topK.insert(entry)
                    }
                }
            }

            // Stage 2: Bit-parallel UInt64 charMask scan for 100% fuzzy/short-query recall.
            // Skip when Stage 1 already filled `topK` with strong trigram matches (since
            // `trigramHits` ranks strictly above zero-hit candidates in `RankedSlot.isBetter`).
            let skipStage2 = query.trigrams.count >= 3 && strongStage1Count >= maxCandidates
            if queryMask != 0 && !skipStage2 {
                let useFullMask = query.trigrams.isEmpty
                    || query.lowercase.contains("/")
                    || query.lowercase.contains(where: \.isWhitespace)
                let slotCount = state.charMasks.count
                for idx in 0..<slotCount {
                    let kind = state.kinds[idx]
                    if kind == Self.deletedKind { continue }
                    if let filterKind, kind != filterKind { continue }
                    if useFullMask {
                        if (state.charMasks[idx] & queryMask) != queryMask { continue }
                    } else {
                        if (state.nameCharMasks[idx] & queryMask) != queryMask { continue }
                    }
                    if state.selectedEpochs[idx] == epoch { continue }

                    state.selectedEpochs[idx] = epoch
                    let hits = state.hitEpochs[idx] == epoch ? Int(state.hitCounts[idx]) : 0
                    let passedNameMask = useFullMask
                        ? (state.nameCharMasks[idx] & queryMask) == queryMask
                        : true
                    let passedCharMask = useFullMask
                        ? true
                        : ((state.charMasks[idx] & queryMask) == queryMask || passedNameMask)
                    let entry = RankedSlot(
                        slot: Int32(idx),
                        trigramHits: hits,
                        passedNameCharMask: passedNameMask,
                        isApp: kind == Self.appKind,
                        passedCharMask: passedCharMask,
                        nameLength: state.nameLengths[idx]
                    )
                    topK.insert(entry)
                }
            }

            let ranked = topK.sortedDescending()
            var results: [Candidate] = []
            results.reserveCapacity(ranked.count)
            for entry in ranked {
                if let item = state.items[Int(entry.slot)] {
                    results.append(
                        Candidate(
                            slot: entry.slot,
                            item: item,
                            trigramHits: entry.trigramHits,
                            passedCharMask: entry.passedCharMask
                        )
                    )
                }
            }
            return results
        }
    }

    @inline(__always)
    private static func encodeKind(_ kind: ItemKind) -> UInt8 {
        switch kind {
        case .application:
            return Self.appKind
        case .folder:
            return Self.folderKind
        case .file:
            return Self.fileKind
        case .systemSetting:
            return Self.systemSettingKind
        }
    }

    @inline(__always)
    private static func encodeNameLength(_ lowercaseName: String) -> UInt16 {
        UInt16(min(lowercaseName.utf8.count, Int(UInt16.max)))
    }

    private static func collectTrigrams(for item: IndexedItem, into set: inout Set<UInt32>) {
        set.removeAll(keepingCapacity: true)
        for trigram in PathTokenizer.trigrams(for: item.lowercaseName) {
            set.insert(trigram)
        }
        if !item.parentName.isEmpty {
            for trigram in PathTokenizer.trigrams(for: item.parentName.lowercased()) {
                set.insert(trigram)
            }
        }
    }

    private static func extractTrigrams(for item: IndexedItem) -> Set<UInt32> {
        var set = Set<UInt32>()
        collectTrigrams(for: item, into: &set)
        return set
    }

    private static func replaceItem(
        _ newItem: IndexedItem,
        atSlot slot: Int32,
        in state: inout State
    ) {
        let idx = Int(slot)
        let oldItem = state.items[idx]

        let oldTrigrams = oldItem.map(Self.extractTrigrams(for:)) ?? []
        let newTrigrams = Self.extractTrigrams(for: newItem)

        for trigram in oldTrigrams where !newTrigrams.contains(trigram) {
            Self.removeSlot(slot, forTrigram: trigram, in: &state.postings)
        }
        for trigram in newTrigrams where !oldTrigrams.contains(trigram) {
            state.postings[trigram, default: []].append(slot)
        }

        if let oldItem, oldItem.id != newItem.id, state.idToSlot[oldItem.id] == slot {
            state.idToSlot.removeValue(forKey: oldItem.id)
        }

        state.items[idx] = newItem
        state.charMasks[idx] = newItem.charMask
        state.nameCharMasks[idx] = PathTokenizer.charMask(for: newItem.lowercaseName)
        state.nameLengths[idx] = Self.encodeNameLength(newItem.lowercaseName)
        state.kinds[idx] = Self.encodeKind(newItem.kind)
        state.stemProfiles[idx] = StemProfile.make(for: newItem)
        state.pathToSlot[newItem.path] = slot
        state.idToSlot[newItem.id] = slot
    }

    private static func removeSlot(
        _ slot: Int32,
        forTrigram trigram: UInt32,
        in postings: inout [UInt32: [Int32]]
    ) {
        guard var list = postings.removeValue(forKey: trigram) else { return }
        if let index = list.firstIndex(of: slot) {
            let lastIndex = list.count - 1
            if index != lastIndex {
                list[index] = list[lastIndex]
            }
            list.removeLast()
        }
        if !list.isEmpty {
            postings[trigram] = list
        }
    }

    private static func emptyQueryCandidates(
        in state: State,
        filterKind: UInt8?,
        maxCandidates: Int
    ) -> [Candidate] {
        var results: [Candidate] = []
        results.reserveCapacity(min(maxCandidates, state.activeCount))

        let allowApps = filterKind == nil || filterKind == Self.appKind
        if allowApps {
            for idx in state.items.indices {
                guard state.kinds[idx] == Self.appKind, let item = state.items[idx] else {
                    continue
                }
                results.append(
                    Candidate(
                        slot: Int32(idx),
                        item: item,
                        trigramHits: 0,
                        passedCharMask: false
                    )
                )
                if results.count >= maxCandidates {
                    return results
                }
            }
        }

        if filterKind == Self.appKind {
            return results
        }

        for idx in state.items.indices {
            let kind = state.kinds[idx]
            if kind == Self.deletedKind || kind == Self.appKind { continue }
            if let filterKind, kind != filterKind { continue }
            guard let item = state.items[idx] else { continue }
            results.append(
                Candidate(
                    slot: Int32(idx),
                    item: item,
                    trigramHits: 0,
                    passedCharMask: false
                )
            )
            if results.count >= maxCandidates {
                break
            }
        }

        return results
    }
}
