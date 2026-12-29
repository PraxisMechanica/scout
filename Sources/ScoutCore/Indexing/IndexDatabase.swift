import Foundation
import os
import SQLite3

public enum IndexDatabaseError: Error, Sendable {
    case openFailed(String)
    case prepareFailed(String)
    case executeFailed(String)
}

public final class IndexDatabase: @unchecked Sendable {
    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private static let frecencyHalfLifeSeconds: Double = 1_209_600.0
    private static let frecencyDecayRate: Double = Foundation.log(2.0) / frecencyHalfLifeSeconds
    private static let recencyHalfLifeSeconds: Double = 604_800.0
    private static let recencyDecayRate: Double = Foundation.log(2.0) / recencyHalfLifeSeconds
    private static let frecencyGlobalWeight: Double = 0.35

    private struct FrecencyEntry: Sendable {
        var score: Double
        var lastUsed: Double
    }

    private struct FrecencyCache: Sendable {
        var globalByPath: [String: FrecencyEntry] = [:]
        var byBucket: [String: [String: [String: FrecencyEntry]]] = [:]

        mutating func set(_ entry: FrecencyEntry, prefix: String, itemPath: String) {
            if prefix.isEmpty {
                globalByPath[itemPath] = entry
                return
            }
            byBucket[Self.bucketKey(for: prefix), default: [:]][prefix, default: [:]][itemPath] = entry
        }

        static func bucketKey(for prefix: String) -> String {
            prefix.count >= 2 ? String(prefix.prefix(2)) : prefix
        }
    }

    private let lock = NSLock()
    private let frecencyCache: OSAllocatedUnfairLock<FrecencyCache>
    private var db: OpaquePointer?

    public init(path: String) throws {
        if path != ":memory:" {
            let parentURL = URL(fileURLWithPath: path).deletingLastPathComponent()
            if !parentURL.path.isEmpty {
                do {
                    try FileManager.default.createDirectory(
                        at: parentURL,
                        withIntermediateDirectories: true
                    )
                } catch {
                    throw IndexDatabaseError.openFailed(
                        "Failed to create parent directory for \(path): \(error.localizedDescription)"
                    )
                }
            }
        }

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(path, &handle, flags, nil)
        guard rc == SQLITE_OK, let openedDB = handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "SQLite error code \(rc)"
            if let handle {
                sqlite3_close_v2(handle)
            }
            throw IndexDatabaseError.openFailed("Failed to open database at \(path): \(message)")
        }

        self.db = openedDB
        do {
            try Self.execute(
                openedDB,
                sql: """
                PRAGMA journal_mode = WAL;
                PRAGMA synchronous = NORMAL;
                PRAGMA foreign_keys = ON;
                PRAGMA busy_timeout = 5000;
                PRAGMA temp_store = MEMORY;
                """
            )
            try Self.execute(
                openedDB,
                sql: """
                CREATE TABLE IF NOT EXISTS index_meta (
                    key TEXT PRIMARY KEY,
                    value TEXT NOT NULL
                );

                CREATE TABLE IF NOT EXISTS items (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    path TEXT UNIQUE NOT NULL,
                    name TEXT NOT NULL,
                    lowercase_name TEXT NOT NULL,
                    lowercase_path TEXT NOT NULL,
                    parent_name TEXT NOT NULL,
                    ext TEXT NOT NULL,
                    kind INTEGER NOT NULL,
                    modified_at REAL NOT NULL,
                    size INTEGER NOT NULL,
                    char_mask INTEGER NOT NULL
                );

                CREATE TABLE IF NOT EXISTS item_vectors (
                    item_id INTEGER PRIMARY KEY REFERENCES items(id) ON DELETE CASCADE,
                    model_id TEXT NOT NULL,
                    vector BLOB NOT NULL
                );

                CREATE TABLE IF NOT EXISTS frecency (
                    query_prefix TEXT NOT NULL,
                    item_path TEXT NOT NULL,
                    score REAL NOT NULL,
                    last_used REAL NOT NULL,
                    PRIMARY KEY (query_prefix, item_path)
                );

                CREATE INDEX IF NOT EXISTS idx_items_kind ON items(kind);
                CREATE INDEX IF NOT EXISTS idx_item_vectors_model_id ON item_vectors(model_id);
                CREATE INDEX IF NOT EXISTS idx_frecency_item_path ON frecency(item_path);
                """
            )
            let initialFrecency = try Self.loadFrecencyCache(openedDB)
            self.frecencyCache = OSAllocatedUnfairLock(initialState: initialFrecency)
        } catch {
            sqlite3_close_v2(openedDB)
            self.db = nil
            throw error
        }
    }

    deinit {
        lock.lock()
        if let handle = db {
            sqlite3_close_v2(handle)
            db = nil
        }
        lock.unlock()
    }

    // MARK: - Metadata

    public func getMeta(_ key: String) throws -> String? {
        try withDB { db in
            let stmt = try Self.prepare(db, sql: "SELECT value FROM index_meta WHERE key = ?1;")
            defer { sqlite3_finalize(stmt) }
            try Self.bindText(stmt, index: 1, value: key, db: db)

            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                return Self.readText(stmt, column: 0)
            }
            if rc == SQLITE_DONE {
                return nil
            }
            throw IndexDatabaseError.executeFailed("Failed to read metadata '\(key)': \(Self.lastError(db))")
        }
    }

    public func setMeta(_ key: String, value: String) throws {
        try withDB { db in
            let stmt = try Self.prepare(
                db,
                sql: """
                INSERT INTO index_meta (key, value)
                VALUES (?1, ?2)
                ON CONFLICT(key) DO UPDATE SET value = excluded.value;
                """
            )
            defer { sqlite3_finalize(stmt) }
            try Self.bindText(stmt, index: 1, value: key, db: db)
            try Self.bindText(stmt, index: 2, value: value, db: db)

            let rc = sqlite3_step(stmt)
            guard rc == SQLITE_DONE else {
                throw IndexDatabaseError.executeFailed("Failed to write metadata '\(key)': \(Self.lastError(db))")
            }
        }
    }

    // MARK: - Items

    public func loadAllItems() throws -> [IndexedItem] {
        try withDB { db in
            let stmt = try Self.prepare(
                db,
                sql: """
                SELECT id, path, name, lowercase_name, lowercase_path, parent_name,
                       ext, kind, modified_at, size, char_mask
                FROM items;
                """
            )
            defer { sqlite3_finalize(stmt) }

            var items: [IndexedItem] = []
            while true {
                let rc = sqlite3_step(stmt)
                if rc == SQLITE_ROW {
                    let id = sqlite3_column_int64(stmt, 0)
                    let path = Self.readText(stmt, column: 1)
                    let name = Self.readText(stmt, column: 2)
                    let lowercaseName = Self.readText(stmt, column: 3)
                    let lowercasePath = Self.readText(stmt, column: 4)
                    let parentName = Self.readText(stmt, column: 5)
                    let ext = Self.readText(stmt, column: 6)
                    let rawKind = Int(sqlite3_column_int64(stmt, 7))
                    let kind = ItemKind(rawValue: rawKind) ?? .file
                    let modifiedAt = sqlite3_column_double(stmt, 8)
                    let size = sqlite3_column_int64(stmt, 9)
                    let charMask = UInt64(bitPattern: sqlite3_column_int64(stmt, 10))
                    items.append(
                        IndexedItem(
                            id: id,
                            path: path,
                            name: name,
                            lowercaseName: lowercaseName,
                            lowercasePath: lowercasePath,
                            parentName: parentName,
                            ext: ext,
                            kind: kind,
                            modifiedAt: modifiedAt,
                            size: size,
                            charMask: charMask
                        )
                    )
                } else if rc == SQLITE_DONE {
                    break
                } else {
                    throw IndexDatabaseError.executeFailed("Failed to load items: \(Self.lastError(db))")
                }
            }
            return items
        }
    }

    public func upsertItems(_ items: [IndexedItem]) throws -> [IndexedItem] {
        guard !items.isEmpty else { return [] }
        return try withDB { db in
            try Self.withTransaction(db) {
                try Self.upsertItemsLocked(db, items: items, trackPathStmt: nil)
            }
        }
    }

    public func replaceAllItems(_ items: [IndexedItem]) throws -> [IndexedItem] {
        try withDB { db in
            try Self.withTransaction(db) {
                try Self.execute(
                    db,
                    sql: "CREATE TEMP TABLE IF NOT EXISTS current_paths (path TEXT PRIMARY KEY);"
                )
                defer {
                    try? Self.execute(db, sql: "DROP TABLE IF EXISTS temp.current_paths;")
                }
                try Self.execute(db, sql: "DELETE FROM temp.current_paths;")

                let trackStmt = try Self.prepare(
                    db,
                    sql: "INSERT OR IGNORE INTO temp.current_paths (path) VALUES (?1);"
                )
                defer { sqlite3_finalize(trackStmt) }

                let saved = try Self.upsertItemsLocked(db, items: items, trackPathStmt: trackStmt)

                try Self.execute(
                    db,
                    sql: """
                    DELETE FROM items
                    WHERE NOT EXISTS (
                        SELECT 1 FROM temp.current_paths WHERE temp.current_paths.path = items.path
                    );
                    """
                )
                return saved
            }
        }
    }

    public func deleteItems(paths: [String]) throws {
        guard !paths.isEmpty else { return }
        try withDB { db in
            try Self.withTransaction(db) {
                let stmt = try Self.prepare(db, sql: "DELETE FROM items WHERE path = ?1;")
                defer { sqlite3_finalize(stmt) }

                for path in paths {
                    sqlite3_reset(stmt)
                    sqlite3_clear_bindings(stmt)
                    try Self.bindText(stmt, index: 1, value: path, db: db)
                    let rc = sqlite3_step(stmt)
                    guard rc == SQLITE_DONE else {
                        throw IndexDatabaseError.executeFailed(
                            "Failed to delete item '\(path)': \(Self.lastError(db))"
                        )
                    }
                }
            }
        }
    }

    public func deleteItems(withPathPrefix prefix: String) throws {
        guard !prefix.isEmpty else { return }
        try withDB { db in
            if let upperBound = Self.nextPrefix(after: prefix) {
                let stmt = try Self.prepare(
                    db,
                    sql: "DELETE FROM items WHERE path >= ?1 AND path < ?2;"
                )
                defer { sqlite3_finalize(stmt) }
                try Self.bindText(stmt, index: 1, value: prefix, db: db)
                try Self.bindText(stmt, index: 2, value: upperBound, db: db)
                let rc = sqlite3_step(stmt)
                guard rc == SQLITE_DONE else {
                    throw IndexDatabaseError.executeFailed(
                        "Failed to delete items with prefix '\(prefix)': \(Self.lastError(db))"
                    )
                }
            } else {
                let stmt = try Self.prepare(
                    db,
                    sql: "DELETE FROM items WHERE path >= ?1;"
                )
                defer { sqlite3_finalize(stmt) }
                try Self.bindText(stmt, index: 1, value: prefix, db: db)
                let rc = sqlite3_step(stmt)
                guard rc == SQLITE_DONE else {
                    throw IndexDatabaseError.executeFailed(
                        "Failed to delete items with prefix '\(prefix)': \(Self.lastError(db))"
                    )
                }
            }
        }
    }

    // MARK: - Vectors

    @discardableResult
    public func upsertVectors(_ entries: [(itemID: Int64, vector: [Float])], modelID: String) throws -> Set<Int64> {
        guard !entries.isEmpty else { return [] }
        return try withDB { db in
            try Self.withTransaction(db) {
                let stmt = try Self.prepare(
                    db,
                    sql: """
                    INSERT INTO item_vectors (item_id, model_id, vector)
                    SELECT ?1, ?2, ?3 WHERE EXISTS (SELECT 1 FROM items WHERE id = ?1)
                    ON CONFLICT(item_id) DO UPDATE SET
                        model_id = excluded.model_id,
                        vector = excluded.vector;
                    """
                )
                defer { sqlite3_finalize(stmt) }

                var persistedIDs: Set<Int64> = []
                persistedIDs.reserveCapacity(entries.count)

                for entry in entries {
                    sqlite3_reset(stmt)
                    sqlite3_clear_bindings(stmt)
                    try Self.bindInt64(stmt, index: 1, value: entry.itemID, db: db)
                    try Self.bindText(stmt, index: 2, value: modelID, db: db)

                    let packed = Self.packFloat16(entry.vector)
                    let blobRC: Int32
                    if packed.isEmpty {
                        blobRC = sqlite3_bind_zeroblob(stmt, 3, 0)
                    } else {
                        blobRC = packed.withUnsafeBytes { buffer in
                            sqlite3_bind_blob(
                                stmt,
                                3,
                                buffer.baseAddress,
                                Int32(buffer.count),
                                Self.sqliteTransient
                            )
                        }
                    }
                    guard blobRC == SQLITE_OK else {
                        throw IndexDatabaseError.executeFailed(
                            "Failed to bind vector for item \(entry.itemID): \(Self.lastError(db))"
                        )
                    }

                    let changesBefore = sqlite3_total_changes(db)
                    let rc = sqlite3_step(stmt)
                    guard rc == SQLITE_DONE else {
                        throw IndexDatabaseError.executeFailed(
                            "Failed to upsert vector for item \(entry.itemID): \(Self.lastError(db))"
                        )
                    }
                    if sqlite3_total_changes(db) != changesBefore {
                        persistedIDs.insert(entry.itemID)
                    }
                }
                return persistedIDs
            }
        }
    }

    public func loadVectors(modelID: String, dimension: Int) throws -> [(itemID: Int64, vector: [Float])] {
        guard dimension >= 0 else { return [] }
        let expectedBytes = dimension * 2

        return try withDB { db in
            let stmt = try Self.prepare(
                db,
                sql: "SELECT item_id, vector FROM item_vectors WHERE model_id = ?1;"
            )
            defer { sqlite3_finalize(stmt) }
            try Self.bindText(stmt, index: 1, value: modelID, db: db)

            var results: [(itemID: Int64, vector: [Float])] = []
            while true {
                let rc = sqlite3_step(stmt)
                if rc == SQLITE_ROW {
                    let byteCount = Int(sqlite3_column_bytes(stmt, 1))
                    guard byteCount == expectedBytes else { continue }
                    let itemID = sqlite3_column_int64(stmt, 0)
                    if expectedBytes == 0 {
                        results.append((itemID: itemID, vector: []))
                    } else if let rawPtr = sqlite3_column_blob(stmt, 1) {
                        let vector = Self.unpackFloat16(from: rawPtr, dimension: dimension)
                        results.append((itemID: itemID, vector: vector))
                    }
                } else if rc == SQLITE_DONE {
                    break
                } else {
                    throw IndexDatabaseError.executeFailed(
                        "Failed to load vectors for model '\(modelID)': \(Self.lastError(db))"
                    )
                }
            }
            return results
        }
    }

    public func itemIDsMissingVectors(modelID: String) throws -> [Int64] {
        try withDB { db in
            let stmt = try Self.prepare(
                db,
                sql: """
                SELECT i.id
                FROM items i
                LEFT JOIN item_vectors v
                    ON v.item_id = i.id AND v.model_id = ?1
                WHERE v.item_id IS NULL;
                """
            )
            defer { sqlite3_finalize(stmt) }
            try Self.bindText(stmt, index: 1, value: modelID, db: db)

            var ids: [Int64] = []
            while true {
                let rc = sqlite3_step(stmt)
                if rc == SQLITE_ROW {
                    ids.append(sqlite3_column_int64(stmt, 0))
                } else if rc == SQLITE_DONE {
                    break
                } else {
                    throw IndexDatabaseError.executeFailed(
                        "Failed to query items missing vectors for '\(modelID)': \(Self.lastError(db))"
                    )
                }
            }
            return ids
        }
    }

    // MARK: - Frecency

    public func recordSelection(queryPrefix: String, itemPath: String, now: Double = Date().timeIntervalSince1970) throws {
        let normalizedPrefix = Self.normalizePrefix(queryPrefix)
        let normalizedPath = Self.normalizeItemPath(itemPath)
        func legacyNFD(_ s: String) -> String? {
            guard !s.utf8.allSatisfy({ $0 < 0x80 }) else { return nil }
            let nfd = s.decomposedStringWithCanonicalMapping
            return nfd.utf8.elementsEqual(s.utf8) ? nil : nfd
        }
        let legacyNFDPrefix = legacyNFD(normalizedPrefix)
        let legacyNFDPath = legacyNFD(normalizedPath)

        try withDB { db in
            let updates = try Self.withTransaction(db) { () -> [(prefix: String, entry: FrecencyEntry)] in
                let selectStmt = try Self.prepare(db, sql: "SELECT score, last_used FROM frecency WHERE query_prefix = ?1 AND item_path = ?2;")
                defer { sqlite3_finalize(selectStmt) }
                let upsertStmt = try Self.prepare(db, sql: "INSERT INTO frecency (query_prefix, item_path, score, last_used) VALUES (?1, ?2, ?3, ?4) ON CONFLICT(query_prefix, item_path) DO UPDATE SET score = excluded.score, last_used = excluded.last_used;")
                defer { sqlite3_finalize(upsertStmt) }
                let deleteStmt = (legacyNFDPath == nil && legacyNFDPrefix == nil) ? nil : try Self.prepare(db, sql: "DELETE FROM frecency WHERE query_prefix = ?1 AND item_path = ?2;")
                defer { if let deleteStmt { sqlite3_finalize(deleteStmt) } }

                var updatedRows: [(prefix: String, entry: FrecencyEntry)] = []
                if !normalizedPrefix.isEmpty {
                    let entry = try Self.recordFrecencyRow(db: db, selectStmt: selectStmt, upsertStmt: upsertStmt, deleteStmt: deleteStmt, prefix: normalizedPrefix, itemPath: normalizedPath, legacyNFDPrefix: legacyNFDPrefix, legacyNFDPath: legacyNFDPath, now: now)
                    updatedRows.append((prefix: normalizedPrefix, entry: entry))
                }
                let globalEntry = try Self.recordFrecencyRow(db: db, selectStmt: selectStmt, upsertStmt: upsertStmt, deleteStmt: deleteStmt, prefix: "", itemPath: normalizedPath, legacyNFDPrefix: nil, legacyNFDPath: legacyNFDPath, now: now)
                updatedRows.append((prefix: "", entry: globalEntry))
                return updatedRows
            }
            frecencyCache.withLock { cache in
                for update in updates { cache.set(update.entry, prefix: update.prefix, itemPath: normalizedPath) }
            }
        }
    }

    public func loadFrecencyScores(queryPrefix: String, now: Double = Date().timeIntervalSince1970) throws -> [String: Double] {
        let normalizedPrefix = Self.normalizePrefix(queryPrefix)
        let bucketKey = FrecencyCache.bucketKey(for: normalizedPrefix)
        let (global, exact) = frecencyCache.withLock { cache in
            (cache.globalByPath, normalizedPrefix.isEmpty ? nil : cache.byBucket[bucketKey]?[normalizedPrefix])
        }
        var scores: [String: Double] = [:]
        scores.reserveCapacity(global.count)
        for (path, entry) in global { scores[path] = Self.decayedScore(entry, now: now) * Self.frecencyGlobalWeight }
        if let exact { for (path, entry) in exact { scores[path, default: 0.0] += Self.decayedScore(entry, now: now) } }
        return scores
    }

    public func loadFrecencySignals(
        queryPrefix: String,
        candidatePaths: Set<String>? = nil,
        topGlobalLimit: Int? = nil,
        now: Double = Date().timeIntervalSince1970
    ) throws -> [String: FrecencySignal] {
        let normalizedPrefix = Self.normalizePrefix(queryPrefix)
        let bucketKey = FrecencyCache.bucketKey(for: normalizedPrefix)
        let (global, bucket) = frecencyCache.withLock { cache in
            (cache.globalByPath, normalizedPrefix.isEmpty ? nil : cache.byBucket[bucketKey])
        }
        let exact = normalizedPrefix.isEmpty ? nil : bucket?[normalizedPrefix]

        var result: [String: FrecencySignal] = [:]
        func setGlobal(_ path: String, _ entry: FrecencyEntry) {
            let d = Self.decayedScore(entry, now: now)
            guard d > 0 else { return }
            let s = result[path] ?? .zero
            result[path] = FrecencySignal(exactPhraseScore: s.exactPhraseScore, exactPhraseRecency: s.exactPhraseRecency, prefixPhraseScore: s.prefixPhraseScore, globalScore: d)
        }

        if let exact {
            let ranked = exact.sorted { $0.value.lastUsed != $1.value.lastUsed ? $0.value.lastUsed > $1.value.lastUsed : ($0.value.score != $1.value.score ? $0.value.score > $1.value.score : $0.key < $1.key) }
            for (rank, (path, entry)) in ranked.enumerated() {
                let age = max(0.0, now - entry.lastUsed)
                let exactScore = entry.score * Foundation.exp(-Self.frecencyDecayRate * age)
                let exactRecency = Foundation.exp(-Self.recencyDecayRate * age) / Double(rank + 1)
                if exactScore > 0 || exactRecency > 0 {
                    result[path] = FrecencySignal(exactPhraseScore: exactScore, exactPhraseRecency: exactRecency, prefixPhraseScore: 0, globalScore: 0)
                }
            }
        }
        if let bucket {
            for (key, entries) in bucket where key.count > normalizedPrefix.count && key.hasPrefix(normalizedPrefix) {
                for (path, entry) in entries {
                    let decayed = Self.decayedScore(entry, now: now)
                    guard decayed > 0 else { continue }
                    let s = result[path] ?? .zero
                    if decayed > s.prefixPhraseScore {
                        result[path] = FrecencySignal(exactPhraseScore: s.exactPhraseScore, exactPhraseRecency: s.exactPhraseRecency, prefixPhraseScore: decayed, globalScore: s.globalScore)
                    }
                }
            }
        }
        if let candidatePaths {
            for path in candidatePaths { if let entry = global[path] { setGlobal(path, entry) } }
            for (path, s) in result where s.globalScore == 0 { if let entry = global[path] { setGlobal(path, entry) } }
        } else if let cap = topGlobalLimit, cap > 0, global.count > cap {
            var top: [(path: String, score: Double)] = []
            top.reserveCapacity(cap)
            var minIdx = 0; var minScore = Double.infinity
            for (path, entry) in global {
                let decayed = Self.decayedScore(entry, now: now)
                guard decayed > 0 else { continue }
                if top.count < cap {
                    if decayed < minScore { minScore = decayed; minIdx = top.count }
                    top.append((path, decayed))
                } else if decayed > minScore {
                    top[minIdx] = (path, decayed)
                    minScore = top[0].score; minIdx = 0
                    for i in 1..<cap where top[i].score < minScore { minScore = top[i].score; minIdx = i }
                }
            }
            for item in top {
                let s = result[item.path] ?? .zero
                result[item.path] = FrecencySignal(exactPhraseScore: s.exactPhraseScore, exactPhraseRecency: s.exactPhraseRecency, prefixPhraseScore: s.prefixPhraseScore, globalScore: item.score)
            }
        } else {
            for (path, entry) in global { setGlobal(path, entry) }
        }
        return result
    }

    private static func normalizePrefix(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .precomposedStringWithCanonicalMapping
    }

    private static func normalizeItemPath(_ raw: String) -> String {
        raw.precomposedStringWithCanonicalMapping
    }

    @inline(__always)
    private static func decayedScore(_ entry: FrecencyEntry, now: Double) -> Double {
        entry.score * Foundation.exp(-frecencyDecayRate * max(0.0, now - entry.lastUsed))
    }

    // MARK: - Private Helpers

    private func withDB<T>(_ body: (OpaquePointer) throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        guard let db else {
            throw IndexDatabaseError.executeFailed("Database connection is closed.")
        }
        return try body(db)
    }

    private static func withTransaction<T>(_ db: OpaquePointer, _ body: () throws -> T) throws -> T {
        try execute(db, sql: "BEGIN IMMEDIATE;")
        do {
            let result = try body()
            try execute(db, sql: "COMMIT;")
            return result
        } catch {
            try? execute(db, sql: "ROLLBACK;")
            throw error
        }
    }

    private static func upsertItemsLocked(
        _ db: OpaquePointer,
        items: [IndexedItem],
        trackPathStmt: OpaquePointer?
    ) throws -> [IndexedItem] {
        let selectStmt = try prepare(
            db,
            sql: "SELECT id, name, modified_at FROM items WHERE path = ?1;"
        )
        defer { sqlite3_finalize(selectStmt) }

        let insertStmt = try prepare(
            db,
            sql: """
            INSERT INTO items (
                path, name, lowercase_name, lowercase_path, parent_name,
                ext, kind, modified_at, size, char_mask
            ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10);
            """
        )
        defer { sqlite3_finalize(insertStmt) }

        let updateStmt = try prepare(
            db,
            sql: """
            UPDATE items
            SET name = ?2,
                lowercase_name = ?3,
                lowercase_path = ?4,
                parent_name = ?5,
                ext = ?6,
                kind = ?7,
                modified_at = ?8,
                size = ?9,
                char_mask = ?10
            WHERE id = ?1
              AND (
                  name != ?2
                  OR lowercase_name != ?3
                  OR lowercase_path != ?4
                  OR parent_name != ?5
                  OR ext != ?6
                  OR kind != ?7
                  OR modified_at != ?8
                  OR size != ?9
                  OR char_mask != ?10
              );
            """
        )
        defer { sqlite3_finalize(updateStmt) }

        let deleteVectorStmt = try prepare(
            db,
            sql: "DELETE FROM item_vectors WHERE item_id = ?1;"
        )
        defer { sqlite3_finalize(deleteVectorStmt) }

        var saved: [IndexedItem] = []
        saved.reserveCapacity(items.count)

        for item in items {
            if let trackPathStmt {
                sqlite3_reset(trackPathStmt)
                sqlite3_clear_bindings(trackPathStmt)
                try bindText(trackPathStmt, index: 1, value: item.path, db: db)
                guard sqlite3_step(trackPathStmt) == SQLITE_DONE else {
                    throw IndexDatabaseError.executeFailed(
                        "Failed to record path '\(item.path)': \(lastError(db))"
                    )
                }
            }

            sqlite3_reset(selectStmt)
            sqlite3_clear_bindings(selectStmt)
            try bindText(selectStmt, index: 1, value: item.path, db: db)

            let selectRC = sqlite3_step(selectStmt)
            let resolvedID: Int64

            if selectRC == SQLITE_ROW {
                let existingID = sqlite3_column_int64(selectStmt, 0)
                let existingName = readText(selectStmt, column: 1)
                let existingModifiedAt = sqlite3_column_double(selectStmt, 2)

                if existingModifiedAt != item.modifiedAt || existingName != item.name {
                    sqlite3_reset(deleteVectorStmt)
                    sqlite3_clear_bindings(deleteVectorStmt)
                    try bindInt64(deleteVectorStmt, index: 1, value: existingID, db: db)
                    guard sqlite3_step(deleteVectorStmt) == SQLITE_DONE else {
                        throw IndexDatabaseError.executeFailed(
                            "Failed to clear stale vector for item \(existingID): \(lastError(db))"
                        )
                    }
                }

                sqlite3_reset(updateStmt)
                sqlite3_clear_bindings(updateStmt)
                try bindInt64(updateStmt, index: 1, value: existingID, db: db)
                try bindText(updateStmt, index: 2, value: item.name, db: db)
                try bindText(updateStmt, index: 3, value: item.lowercaseName, db: db)
                try bindText(updateStmt, index: 4, value: item.lowercasePath, db: db)
                try bindText(updateStmt, index: 5, value: item.parentName, db: db)
                try bindText(updateStmt, index: 6, value: item.ext, db: db)
                try bindInt64(updateStmt, index: 7, value: Int64(item.kind.rawValue), db: db)
                try bindDouble(updateStmt, index: 8, value: item.modifiedAt, db: db)
                try bindInt64(updateStmt, index: 9, value: item.size, db: db)
                try bindInt64(updateStmt, index: 10, value: Int64(bitPattern: item.charMask), db: db)

                guard sqlite3_step(updateStmt) == SQLITE_DONE else {
                    throw IndexDatabaseError.executeFailed(
                        "Failed to update item '\(item.path)': \(lastError(db))"
                    )
                }
                resolvedID = existingID
            } else if selectRC == SQLITE_DONE {
                sqlite3_reset(insertStmt)
                sqlite3_clear_bindings(insertStmt)
                try bindText(insertStmt, index: 1, value: item.path, db: db)
                try bindText(insertStmt, index: 2, value: item.name, db: db)
                try bindText(insertStmt, index: 3, value: item.lowercaseName, db: db)
                try bindText(insertStmt, index: 4, value: item.lowercasePath, db: db)
                try bindText(insertStmt, index: 5, value: item.parentName, db: db)
                try bindText(insertStmt, index: 6, value: item.ext, db: db)
                try bindInt64(insertStmt, index: 7, value: Int64(item.kind.rawValue), db: db)
                try bindDouble(insertStmt, index: 8, value: item.modifiedAt, db: db)
                try bindInt64(insertStmt, index: 9, value: item.size, db: db)
                try bindInt64(insertStmt, index: 10, value: Int64(bitPattern: item.charMask), db: db)

                guard sqlite3_step(insertStmt) == SQLITE_DONE else {
                    throw IndexDatabaseError.executeFailed(
                        "Failed to insert item '\(item.path)': \(lastError(db))"
                    )
                }
                resolvedID = sqlite3_last_insert_rowid(db)
            } else {
                throw IndexDatabaseError.executeFailed(
                    "Failed to look up item '\(item.path)': \(lastError(db))"
                )
            }

            saved.append(
                IndexedItem(
                    id: resolvedID,
                    path: item.path,
                    name: item.name,
                    lowercaseName: item.lowercaseName,
                    lowercasePath: item.lowercasePath,
                    parentName: item.parentName,
                    ext: item.ext,
                    kind: item.kind,
                    modifiedAt: item.modifiedAt,
                    size: item.size,
                    charMask: item.charMask
                )
            )
        }

        return saved
    }

    private static func loadFrecencyCache(_ db: OpaquePointer) throws -> FrecencyCache {
        let stmt = try prepare(
            db,
            sql: "SELECT query_prefix, item_path, score, last_used FROM frecency;"
        )
        defer { sqlite3_finalize(stmt) }

        var cache = FrecencyCache()
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                let prefix = normalizePrefix(readText(stmt, column: 0))
                let itemPath = normalizeItemPath(readText(stmt, column: 1))
                let score = sqlite3_column_double(stmt, 2)
                let lastUsed = sqlite3_column_double(stmt, 3)
                cache.set(FrecencyEntry(score: score, lastUsed: lastUsed), prefix: prefix, itemPath: itemPath)
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw IndexDatabaseError.executeFailed(
                    "Failed to load frecency cache: \(lastError(db))"
                )
            }
        }
        return cache
    }

    private static func recordFrecencyRow(
        db: OpaquePointer, selectStmt: OpaquePointer, upsertStmt: OpaquePointer, deleteStmt: OpaquePointer?,
        prefix: String, itemPath: String, legacyNFDPrefix: String?, legacyNFDPath: String?, now: Double
    ) throws -> FrecencyEntry {
        func step(_ stmt: OpaquePointer, _ p: String, _ path: String) throws -> Int32 {
            sqlite3_reset(stmt); sqlite3_clear_bindings(stmt)
            try bindText(stmt, index: 1, value: p, db: db)
            try bindText(stmt, index: 2, value: path, db: db)
            return sqlite3_step(stmt)
        }
        var newScore = 1.0
        for p in (legacyNFDPrefix.map { [prefix, $0] } ?? [prefix]) {
            for path in (legacyNFDPath.map { [itemPath, $0] } ?? [itemPath]) {
                let rc = try step(selectStmt, p, path)
                if rc == SQLITE_ROW {
                    newScore += sqlite3_column_double(selectStmt, 0) * Foundation.exp(-frecencyDecayRate * max(0.0, now - sqlite3_column_double(selectStmt, 1)))
                    if let deleteStmt, !(p.utf8.elementsEqual(prefix.utf8) && path.utf8.elementsEqual(itemPath.utf8)) {
                        guard try step(deleteStmt, p, path) == SQLITE_DONE else {
                            throw IndexDatabaseError.executeFailed("Failed to delete legacy frecency for '\(path)': \(lastError(db))")
                        }
                    }
                } else if rc != SQLITE_DONE {
                    throw IndexDatabaseError.executeFailed("Failed to read frecency for '\(path)': \(lastError(db))")
                }
            }
        }
        sqlite3_reset(upsertStmt); sqlite3_clear_bindings(upsertStmt)
        try bindText(upsertStmt, index: 1, value: prefix, db: db)
        try bindText(upsertStmt, index: 2, value: itemPath, db: db)
        try bindDouble(upsertStmt, index: 3, value: newScore, db: db)
        try bindDouble(upsertStmt, index: 4, value: now, db: db)
        guard sqlite3_step(upsertStmt) == SQLITE_DONE else {
            throw IndexDatabaseError.executeFailed("Failed to update frecency for '\(itemPath)': \(lastError(db))")
        }
        return FrecencyEntry(score: newScore, lastUsed: now)
    }

    private static func prepare(_ db: OpaquePointer, sql: String) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let prepared = stmt else {
            throw IndexDatabaseError.prepareFailed("SQL prepare failed: \(lastError(db))")
        }
        return prepared
    }

    private static func execute(_ db: OpaquePointer, sql: String) throws {
        var errorPtr: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errorPtr)
        if rc != SQLITE_OK {
            let message = errorPtr.map { String(cString: $0) } ?? lastError(db)
            if let errorPtr {
                sqlite3_free(errorPtr)
            }
            throw IndexDatabaseError.executeFailed("SQL execute failed: \(message)")
        }
    }

    private static func lastError(_ db: OpaquePointer) -> String {
        String(cString: sqlite3_errmsg(db))
    }

    private static func bindText(
        _ stmt: OpaquePointer,
        index: Int32,
        value: String,
        db: OpaquePointer
    ) throws {
        let rc = value.utf8.withContiguousStorageIfAvailable { buffer -> Int32 in
            guard let baseAddress = buffer.baseAddress else {
                return sqlite3_bind_text(stmt, index, "", 0, sqliteTransient)
            }
            return baseAddress.withMemoryRebound(to: CChar.self, capacity: buffer.count) { ptr in
                sqlite3_bind_text(stmt, index, ptr, Int32(buffer.count), sqliteTransient)
            }
        } ?? value.withCString { cString in
            sqlite3_bind_text(stmt, index, cString, -1, sqliteTransient)
        }
        guard rc == SQLITE_OK else {
            throw IndexDatabaseError.executeFailed(
                "Failed to bind text at index \(index): \(lastError(db))"
            )
        }
    }

    private static func bindInt64(
        _ stmt: OpaquePointer,
        index: Int32,
        value: Int64,
        db: OpaquePointer
    ) throws {
        let rc = sqlite3_bind_int64(stmt, index, value)
        guard rc == SQLITE_OK else {
            throw IndexDatabaseError.executeFailed(
                "Failed to bind integer at index \(index): \(lastError(db))"
            )
        }
    }

    private static func bindDouble(
        _ stmt: OpaquePointer,
        index: Int32,
        value: Double,
        db: OpaquePointer
    ) throws {
        let rc = sqlite3_bind_double(stmt, index, value)
        guard rc == SQLITE_OK else {
            throw IndexDatabaseError.executeFailed(
                "Failed to bind double at index \(index): \(lastError(db))"
            )
        }
    }

    private static func readText(_ stmt: OpaquePointer, column: Int32) -> String {
        guard let ptr = sqlite3_column_text(stmt, column) else {
            return ""
        }
        let byteCount = Int(sqlite3_column_bytes(stmt, column))
        guard byteCount > 0 else {
            return ""
        }
        let buffer = UnsafeBufferPointer(start: ptr, count: byteCount)
        return String(decoding: buffer, as: UTF8.self)
    }

    static func packFloat16(_ vector: [Float]) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: vector.count * 2)
        for (index, value) in vector.enumerated() {
            let bits = floatToBinary16Bits(value)
            bytes[index * 2] = UInt8(truncatingIfNeeded: bits)
            bytes[index * 2 + 1] = UInt8(truncatingIfNeeded: bits >> 8)
        }
        return bytes
    }

    static func unpackFloat16(from rawPointer: UnsafeRawPointer, dimension: Int) -> [Float] {
        let bytes = rawPointer.assumingMemoryBound(to: UInt8.self)
        var vector = [Float]()
        vector.reserveCapacity(dimension)
        for index in 0..<dimension {
            let lo = UInt16(bytes[index * 2])
            let hi = UInt16(bytes[index * 2 + 1])
            let bits = lo | (hi << 8)
            vector.append(binary16BitsToFloat(bits))
        }
        return vector
    }

    private static func floatToBinary16Bits(_ value: Float) -> UInt16 {
        let bits = value.bitPattern
        let sign = UInt16((bits >> 16) & 0x8000)
        let exponent = Int((bits >> 23) & 0xFF)
        let mantissa = bits & 0x007F_FFFF

        if exponent == 0xFF {
            if mantissa == 0 {
                return sign | 0x7C00
            }
            return sign | 0x7E00 | UInt16(mantissa >> 13)
        }

        if exponent == 0 {
            return sign
        }

        let halfExponent = exponent - 112
        if halfExponent >= 31 {
            return sign | 0x7C00
        }

        if halfExponent <= 0 {
            if halfExponent < -10 {
                return sign
            }
            let fullMantissa = mantissa | 0x0080_0000
            let shift = 14 - halfExponent
            let subnormal = fullMantissa >> shift
            let halfway = UInt32(1) << (shift - 1)
            let remainder = fullMantissa & ((UInt32(1) << shift) - 1)
            let roundUp = remainder > halfway || (remainder == halfway && (subnormal & 1) != 0)
            return sign | UInt16(subnormal + (roundUp ? 1 : 0))
        }

        let roundedMantissa = mantissa >> 13
        let remainder = mantissa & 0x1FFF
        let roundUp = remainder > 0x1000 || (remainder == 0x1000 && (roundedMantissa & 1) != 0)
        return sign | UInt16((halfExponent << 10) + Int(roundedMantissa + (roundUp ? 1 : 0)))
    }

    private static func binary16BitsToFloat(_ bits: UInt16) -> Float {
        let sign = UInt32(bits & 0x8000) << 16
        let exponent = UInt32((bits >> 10) & 0x1F)
        let mantissa = UInt32(bits & 0x03FF)

        if exponent == 0 {
            if mantissa == 0 {
                return Float(bitPattern: sign)
            }
            var normalized = mantissa
            var floatExponent: UInt32 = 113
            while (normalized & 0x0400) == 0 {
                normalized <<= 1
                floatExponent -= 1
            }
            normalized &= 0x03FF
            return Float(bitPattern: sign | (floatExponent << 23) | (normalized << 13))
        }

        if exponent == 0x1F {
            if mantissa == 0 {
                return Float(bitPattern: sign | 0x7F80_0000)
            }
            return Float(bitPattern: sign | 0x7FC0_0000 | (mantissa << 13))
        }

        let floatExponent = exponent + 112
        return Float(bitPattern: sign | (floatExponent << 23) | (mantissa << 13))
    }

    private static func nextPrefix(after prefix: String) -> String? {
        var scalars = Array(prefix.unicodeScalars)
        while let last = scalars.last {
            let value = last.value
            let nextValue: UInt32?
            if value < 0xD7FF {
                nextValue = value + 1
            } else if value == 0xD7FF {
                nextValue = 0xE000
            } else if value < 0x10FFFF {
                nextValue = value + 1
            } else {
                nextValue = nil
            }

            if let nextValue, let nextScalar = Unicode.Scalar(nextValue) {
                scalars[scalars.count - 1] = nextScalar
                var result = String.UnicodeScalarView()
                result.append(contentsOf: scalars)
                return String(result)
            }
            scalars.removeLast()
        }
        return nil
    }
}
