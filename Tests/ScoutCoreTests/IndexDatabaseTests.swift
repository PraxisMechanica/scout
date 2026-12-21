import Foundation
import Testing
@testable import ScoutCore

@Suite("IndexDatabase Persistence and Frecency")
struct IndexDatabaseTests {
    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("scout-db-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Supports in-memory and WAL temp-file upsert, load, replace, and deletes")
    func persistenceLifecycle() throws {
        let memoryDB = try IndexDatabase(path: ":memory:")
        try verifyCRUDAndReplace(on: memoryDB)

        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbURL = tempDir.appendingPathComponent("nested/index.sqlite3")
        do {
            let fileDB = try IndexDatabase(path: dbURL.path)
            try verifyCRUDAndReplace(on: fileDB)
            try fileDB.setMeta("fsevent_id", value: "987654")
            #expect(try fileDB.getMeta("fsevent_id") == "987654")
            #expect(try fileDB.getMeta("missing_key") == nil)
        }

        // Reopen WAL database from disk and verify committed state survives.
        let reopened = try IndexDatabase(path: dbURL.path)
        let persisted = try reopened.loadAllItems()
        #expect(persisted.count == 2)
        #expect(Set(persisted.map(\.path)) == ["/Users/test/keep.txt", "/Users/test/fresh.md"])
        #expect(try reopened.getMeta("fsevent_id") == "987654")
    }

    private func verifyCRUDAndReplace(on db: IndexDatabase) throws {
        let alpha = IndexedItem(
            path: "/Users/test/keep.txt",
            kind: .file,
            modifiedAt: 1_700_000_001,
            size: 128
        )
        let stale = IndexedItem(
            path: "/Users/test/stale/old.pdf",
            kind: .file,
            modifiedAt: 1_700_000_002,
            size: 256
        )
        let staleSibling = IndexedItem(
            path: "/Users/test/stale/nested/deep.log",
            kind: .file,
            modifiedAt: 1_700_000_003,
            size: 512
        )
        let exactDelete = IndexedItem(
            path: "/Users/test/delete_me.txt",
            kind: .file,
            modifiedAt: 1_700_000_004,
            size: 64
        )
        let prefixSurvivor = IndexedItem(
            path: "/Users/test/stale2/survivor.txt",
            kind: .file,
            modifiedAt: 1_700_000_005,
            size: 32
        )

        let saved = try db.upsertItems([alpha, stale, staleSibling, exactDelete, prefixSurvivor])
        #expect(saved.count == 5)
        let byPath = Dictionary(uniqueKeysWithValues: saved.map { ($0.path, $0) })

        let keepID = try #require(byPath[alpha.path]?.id)
        let staleID = try #require(byPath[stale.path]?.id)
        let modelID = "test-model-v1"
        try db.upsertVectors(
            [
                (itemID: keepID, vector: [0.5, -0.25, 0.75, 0.1]),
                (itemID: staleID, vector: [0.1, 0.2, 0.3, 0.4]),
            ],
            modelID: modelID
        )

        // Updating size alone without changing name/modifiedAt preserves vector.
        let fresh = IndexedItem(
            path: "/Users/test/fresh.md",
            kind: .file,
            modifiedAt: 1_700_000_010,
            size: 900
        )
        let replaced = try db.replaceAllItems([alpha, fresh, exactDelete, stale, staleSibling, prefixSurvivor])
        #expect(replaced.count == 6)

        // Now prune `stale`, `staleSibling`, and `prefixSurvivor` via replaceAllItems.
        _ = try db.replaceAllItems([alpha, fresh, exactDelete])
        let afterReplace = try db.loadAllItems()
        #expect(Set(afterReplace.map(\.path)) == [alpha.path, fresh.path, exactDelete.path])

        // Verify unchanged item's vector survived while stale item's vector cascaded away.
        let vectorsAfterReplace = try db.loadVectors(modelID: modelID, dimension: 4)
        #expect(vectorsAfterReplace.map(\.itemID) == [keepID])

        // Verify deleteItems(paths:) removes exact path.
        try db.deleteItems(paths: [exactDelete.path])
        let afterExactDelete = try db.loadAllItems()
        #expect(Set(afterExactDelete.map(\.path)) == [alpha.path, fresh.path])

        // Verify deleteItems(withPathPrefix:) removes subtree without touching sibling prefix.
        _ = try db.upsertItems([stale, staleSibling, prefixSurvivor])
        try db.deleteItems(withPathPrefix: "/Users/test/stale/")
        let afterPrefixDelete = try db.loadAllItems()
        #expect(
            Set(afterPrefixDelete.map(\.path))
                == [alpha.path, fresh.path, prefixSurvivor.path]
        )

        // Remove prefixSurvivor to leave exact expected state for reopen check.
        try db.deleteItems(paths: [prefixSurvivor.path])
        #expect(try db.loadAllItems().count == 2)
    }

    @Test("Round-trips charMask with bit 63 set without signed Int64 overflow")
    func charMaskBit63RoundTrip() throws {
        let db = try IndexDatabase(path: ":memory:")
        let highBitMask: UInt64 = (UInt64(1) << 63) | (UInt64(1) << 39) | (UInt64(1) << 26) | 0b1010_1011
        let item = IndexedItem(
            id: 0,
            path: "/Users/test/café_日本語.pdf",
            name: "café_日本語.pdf",
            lowercaseName: "café_日本語.pdf",
            lowercasePath: "/users/test/café_日本語.pdf",
            parentName: "test",
            ext: "pdf",
            kind: .file,
            modifiedAt: 1_700_000_100,
            size: 2048,
            charMask: highBitMask
        )

        let saved = try db.upsertItems([item])
        #expect(saved.count == 1)
        #expect(saved[0].charMask == highBitMask)

        let loaded = try db.loadAllItems()
        #expect(loaded.count == 1)
        #expect(loaded[0].charMask == highBitMask)
        #expect((loaded[0].charMask & (UInt64(1) << 63)) != 0)
    }

    @Test("Round-trips Float16 vectors within tolerance and reports missing vector item IDs")
    func float16VectorRoundTripAndMissingIDs() throws {
        let db = try IndexDatabase(path: ":memory:")
        let items = [
            IndexedItem(path: "/docs/a.txt", kind: .file, modifiedAt: 100, size: 10),
            IndexedItem(path: "/docs/b.txt", kind: .file, modifiedAt: 100, size: 20),
            IndexedItem(path: "/docs/c.txt", kind: .file, modifiedAt: 100, size: 30),
        ]
        let saved = try db.upsertItems(items)
        #expect(saved.count == 3)

        let modelID = "float16-test-model"
        let missingBefore = try db.itemIDsMissingVectors(modelID: modelID)
        #expect(Set(missingBefore) == Set(saved.map(\.id)))

        let originalVector: [Float] = (0..<368).map { idx in
            let angle = Float(idx) * 0.173
            return sinf(angle) * 0.5
        }

        try db.upsertVectors(
            [
                (itemID: saved[0].id, vector: originalVector),
                (itemID: saved[2].id, vector: originalVector.reversed()),
            ],
            modelID: modelID
        )

        let missingAfter = try db.itemIDsMissingVectors(modelID: modelID)
        #expect(missingAfter == [saved[1].id])

        // Different model ID should report all items as missing.
        let missingOtherModel = try db.itemIDsMissingVectors(modelID: "other-model")
        #expect(Set(missingOtherModel) == Set(saved.map(\.id)))

        let loaded = try db.loadVectors(modelID: modelID, dimension: 368)
        #expect(loaded.count == 2)
        let loadedByID = Dictionary(uniqueKeysWithValues: loaded.map { ($0.itemID, $0.vector) })
        let decoded = try #require(loadedByID[saved[0].id])
        #expect(decoded.count == originalVector.count)

        for i in originalVector.indices {
            #expect(abs(decoded[i] - originalVector[i]) < 0.005)
        }

        // Updating name or modifiedAt clears stale vector automatically.
        let renamed = IndexedItem(
            path: saved[0].path,
            name: "a_renamed.txt",
            kind: .file,
            modifiedAt: 100,
            size: 10
        )
        _ = try db.upsertItems([renamed])
        let missingAfterRename = try db.itemIDsMissingVectors(modelID: modelID)
        #expect(Set(missingAfterRename) == Set([saved[0].id, saved[1].id]))
    }

    @Test("Frecency prefers exact prefix matches over global fallback and decays with 14-day half-life")
    func frecencyScoringAndDecay() throws {
        let db = try IndexDatabase(path: ":memory:")
        let baseTime: Double = 1_700_000_000
        let halfLife: Double = 1_209_600.0 // 14 days

        let exactPath = "/docs/budget_2025.xlsx"
        let globalPath = "/docs/budget_archive.xlsx"
        let oldPath = "/docs/budget_old.xlsx"

        try db.recordSelection(queryPrefix: "bud", itemPath: exactPath, now: baseTime)
        try db.recordSelection(queryPrefix: "fin", itemPath: globalPath, now: baseTime)
        try db.recordSelection(queryPrefix: "bud", itemPath: oldPath, now: baseTime)

        let scoresAtBase = try db.loadFrecencyScores(queryPrefix: "bud", now: baseTime)
        let exactScore = try #require(scoresAtBase[exactPath])
        let globalScore = try #require(scoresAtBase[globalPath])
        // Exact prefix gets 1.0 (prefix) + 0.35 (global) = 1.35; unrelated prefix gets only 0.35 (global).
        #expect(exactScore > globalScore)
        #expect(abs(exactScore - 1.35) < 1e-6)
        #expect(abs(globalScore - 0.35) < 1e-6)

        // Advance clock by exactly 14 days and verify exponential decay halves the score.
        let scoresAfterOneHalfLife = try db.loadFrecencyScores(
            queryPrefix: "bud",
            now: baseTime + halfLife
        )
        let decayedExact = try #require(scoresAfterOneHalfLife[exactPath])
        let decayedOld = try #require(scoresAfterOneHalfLife[oldPath])
        #expect(abs(decayedExact - (exactScore * 0.5)) < 1e-5)
        #expect(abs(decayedOld - (exactScore * 0.5)) < 1e-5)

        // Advance another 14 days (28 days total -> 1/4 score).
        let scoresAfterTwoHalfLives = try db.loadFrecencyScores(
            queryPrefix: "bud",
            now: baseTime + 2.0 * halfLife
        )
        let quarterExact = try #require(scoresAfterTwoHalfLives[exactPath])
        #expect(abs(quarterExact - (exactScore * 0.25)) < 1e-5)

        // Empty query returns global fallback scores.
        let emptyScores = try db.loadFrecencyScores(queryPrefix: "", now: baseTime)
        #expect(abs((emptyScores[exactPath] ?? 0) - 0.35) < 1e-6)
    }

    @Test("upsertVectors handles mixed existing and deleted/nonexistent item IDs without FK rollback")
    func upsertVectorsMixedBatchPartialPersistence() throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbURL = tempDir.appendingPathComponent("vectors.sqlite3")
        let db = try IndexDatabase(path: dbURL.path)

        let keepA = IndexedItem(path: "/docs/keep_a.txt", kind: .file, modifiedAt: 100, size: 10)
        let keepB = IndexedItem(path: "/docs/keep_b.txt", kind: .file, modifiedAt: 100, size: 20)
        let deleted = IndexedItem(path: "/docs/deleted.txt", kind: .file, modifiedAt: 100, size: 30)
        let saved = try db.upsertItems([keepA, keepB, deleted])
        let byPath = Dictionary(uniqueKeysWithValues: saved.map { ($0.path, $0.id) })

        let idA = try #require(byPath[keepA.path])
        let idB = try #require(byPath[keepB.path])
        let deletedID = try #require(byPath[deleted.path])
        try db.deleteItems(paths: [deleted.path])

        let modelID = "mixed-batch-model"
        let vecA: [Float] = [0.25, -0.5, 0.75, 0.125]
        let vecB: [Float] = [-0.125, 0.5, -0.25, 0.75]
        let vecDeleted: [Float] = [1.0, 0.0, 0.0, 0.0]

        let persistedIDs = try db.upsertVectors(
            [
                (itemID: idA, vector: vecA),
                (itemID: deletedID, vector: vecDeleted),
                (itemID: idB, vector: vecB),
            ],
            modelID: modelID
        )
        #expect(persistedIDs == Set([idA, idB]))

        let reopened = try IndexDatabase(path: dbURL.path)
        let loaded = try reopened.loadVectors(modelID: modelID, dimension: 4)
        let loadedByID = Dictionary(uniqueKeysWithValues: loaded.map { ($0.itemID, $0.vector) })
        #expect(Set(loadedByID.keys) == Set([idA, idB]))

        let decodedA = try #require(loadedByID[idA])
        let decodedB = try #require(loadedByID[idB])
        for i in 0..<4 {
            #expect(abs(decodedA[i] - vecA[i]) < 0.005)
            #expect(abs(decodedB[i] - vecB[i]) < 0.005)
        }
    }

    @Test("loadFrecencyScores reflects recordSelection via in-memory cache and matches fresh reopen")
    func frecencyCacheMatchesReopenedDatabase() throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbURL = tempDir.appendingPathComponent("frecency.sqlite3")
        let baseTime: Double = 1_700_000_000
        let pathA = "/docs/alpha.md"
        let pathB = "/docs/alphabet.md"

        let db = try IndexDatabase(path: dbURL.path)
        try db.recordSelection(queryPrefix: "alp", itemPath: pathA, now: baseTime)
        try db.recordSelection(queryPrefix: "alp", itemPath: pathA, now: baseTime + 60)
        try db.recordSelection(queryPrefix: "bet", itemPath: pathB, now: baseTime + 120)

        let queryTime = baseTime + 3_600
        let cachedAlp = try db.loadFrecencyScores(queryPrefix: "alp", now: queryTime)
        let cachedEmpty = try db.loadFrecencyScores(queryPrefix: "", now: queryTime)

        let freshDB = try IndexDatabase(path: dbURL.path)
        let reloadedAlp = try freshDB.loadFrecencyScores(queryPrefix: "alp", now: queryTime)
        let reloadedEmpty = try freshDB.loadFrecencyScores(queryPrefix: "", now: queryTime)

        #expect(cachedAlp.keys == reloadedAlp.keys)
        for (path, score) in cachedAlp {
            let reloaded = try #require(reloadedAlp[path])
            #expect(abs(score - reloaded) < 1e-12)
        }
        #expect(cachedEmpty.keys == reloadedEmpty.keys)
        for (path, score) in cachedEmpty {
            let reloaded = try #require(reloadedEmpty[path])
            #expect(abs(score - reloaded) < 1e-12)
        }
    }

    #if arch(arm64)
    @Test("Portable binary16 encoding and decoding match native Float16 bit-for-bit on arm64")
    func portableBinary16MatchesNativeFloat16() {
        var inputs: [Float] = [
            0.0,
            -0.0,
            1.0,
            -1.0,
            0.5,
            -0.5,
            0.1,
            -0.1,
            3.1415927,
            -3.1415927,
            Float.leastNonzeroMagnitude,
            -Float.leastNonzeroMagnitude,
            Float.leastNormalMagnitude,
            -Float.leastNormalMagnitude,
            // Subnormal and tie-to-even boundaries around 2^-25, 2^-24, 2^-14.
            Float(bitPattern: 0x3300_0000), // exact 2^-25 (ties to 0)
            Float(bitPattern: 0x3300_0001), // just above 2^-25 (rounds up to min subnormal)
            Float(bitPattern: 0xB300_0000), // -2^-25
            Float(bitPattern: 0xB300_0001), // just below -2^-25
            Float(bitPattern: 0x3380_0000), // smallest subnormal 2^-24
            Float(bitPattern: 0x33C0_0000), // tie between 1 and 2 * 2^-24 (rounds to even 2)
            Float(bitPattern: 0x3420_0000), // tie between 2 and 3 * 2^-24 (rounds to even 2)
            Float(bitPattern: 0x387F_D000), // tie below largest subnormal
            Float(bitPattern: 0x387F_F000), // rounds largest subnormal up to min normal 2^-14
            Float(bitPattern: 0x3880_0000), // smallest normal 2^-14
            // Normal rounding ties and overflow boundaries around 65504..65536.
            Float(bitPattern: 0x3F80_1000), // tie at 1.0 + 0.5 ulp (rounds to even 1.0)
            Float(bitPattern: 0x3F80_3000), // tie at 1.0 + 1.5 ulp (rounds to even 1.0 + 2 ulp)
            65504.0,                        // max finite binary16
            -65504.0,
            65519.0,                        // just below overflow tie (rounds to 65504)
            65520.0,                        // exact overflow tie (rounds to +inf)
            -65520.0,                       // exact negative overflow tie (rounds to -inf)
            65536.0,
            -65536.0,
            Float.greatestFiniteMagnitude,
            -Float.greatestFiniteMagnitude,
            Float.infinity,
            -Float.infinity,
            Float.nan,
            Float.signalingNaN,
            Float(bitPattern: 0x7FC0_0001), // quiet NaN with payload bit dropped
            Float(bitPattern: 0x7FC0_2000), // quiet NaN with preserved payload bit
            Float(bitPattern: 0xFFC1_2000), // negative quiet NaN with payload
            Float(bitPattern: 0x7F80_2000), // signaling NaN with payload
        ]

        // Include every Float value representable by binary16.
        for raw in UInt16.min...UInt16.max {
            inputs.append(Float(Float16(bitPattern: raw)))
        }

        let packed = IndexDatabase.packFloat16(inputs)
        #expect(packed.count == inputs.count * 2)
        for (index, value) in inputs.enumerated() {
            let expected = Float16(value).bitPattern
            let actual = UInt16(packed[index * 2]) | (UInt16(packed[index * 2 + 1]) << 8)
            #expect(actual == expected, "pack mismatch at index \(index) for \(value.bitPattern): actual \(actual) != expected \(expected)")
        }

        // Verify unpack across all 65,536 possible binary16 bit patterns.
        let allBits = Array(UInt16.min...UInt16.max)
        var rawBytes = [UInt8](repeating: 0, count: allBits.count * 2)
        for (index, bits) in allBits.enumerated() {
            rawBytes[index * 2] = UInt8(truncatingIfNeeded: bits)
            rawBytes[index * 2 + 1] = UInt8(truncatingIfNeeded: bits >> 8)
        }
        let unpacked = rawBytes.withUnsafeBytes { buffer in
            IndexDatabase.unpackFloat16(from: buffer.baseAddress!, dimension: allBits.count)
        }
        #expect(unpacked.count == allBits.count)
        for (index, bits) in allBits.enumerated() {
            let expected = Float(Float16(bitPattern: bits)).bitPattern
            let actual = unpacked[index].bitPattern
            #expect(actual == expected, "unpack mismatch for 0x\(String(bits, radix: 16)): actual 0x\(String(actual, radix: 16)) != expected 0x\(String(expected, radix: 16))")
        }
    }
    #endif
}
