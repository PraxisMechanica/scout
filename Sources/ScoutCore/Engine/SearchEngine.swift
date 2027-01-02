import Darwin
import Dispatch
import Foundation

public final class SearchEngine: @unchecked Sendable {
    private static let metaFSEventIDKey = "fsevent_id"
    private static let metaConfigFingerprintKey = "config_fingerprint"
    private static let metaEmbedderIDKey = "embedder_id"
    private static let embeddingBatchSize = 256
    private static let ignoredEntryNames: Set<String> = APFSCrawler.ignoredEntryNames
    private static let opaqueBundleExtensions: Set<String> = APFSCrawler.opaqueBundleExtensions

    public let config: SearchConfig
    public let database: IndexDatabase
    public let trigramIndex: TrigramIndex
    public let vectorIndex: VectorIndex
    public let embedder: any TextEmbedder
    public let documentExtractor: any DocumentExtractor
    public let systemSettingsSource: SystemSettingsSearchSource?

    private let crawler: any FileSystemCrawler
    private let watcherFactory: any FileSystemWatcherFactory
    private let weights: HybridRanker.Weights
    private let primarySource: IndexedFileSearchSource
    private let normalizedRoots: [String]
    private let rootMappings: [(logical: String, canonical: String)]
    private let normalizedExcludedPrefixes: [(exact: String, withSlash: String)]
    private let configFingerprint: String
    private let eventQueue = DispatchQueue(label: "com.scout.search-engine.events", qos: .utility)

    private let lock = NSLock()
    private var extraSources: [any SearchSource]
    private var status: IndexStatus = .idle(totalItems: 0, vectorItems: 0)
    private var statusHandler: (@Sendable (IndexStatus) -> Void)?
    private var watcher: (any FileSystemWatcher)?
    private var embedTask: Task<Void, Never>?
    private var rescanTask: Task<Void, Never>?
    private var rescanTaskID: UInt64 = 0
    private var lastInaccessibleRoots: [String] = []
    private var pathToItemID: [String: Int64] = [:]
    private var lifecycleGeneration: UInt64 = 0

    public init(
        config: SearchConfig = .default(),
        embedder: any TextEmbedder = HybridWordEmbedder(),
        documentExtractor: any DocumentExtractor = FilenameDocumentExtractor(),
        extraSources: [any SearchSource] = [],
        weights: HybridRanker.Weights = .default,
        crawler: (any FileSystemCrawler)? = nil,
        watcherFactory: any FileSystemWatcherFactory = FSEventsWatcherFactory(),
        systemSettingsCatalog: (any SystemSettingsCatalog)? = nil
    ) throws {
        self.config = config
        self.database = try IndexDatabase(path: config.databasePath)
        self.trigramIndex = TrigramIndex()
        self.vectorIndex = VectorIndex(dimension: embedder.dimension)
        self.embedder = embedder
        self.documentExtractor = documentExtractor
        self.crawler = crawler ?? APFSCrawler(config: config)
        self.watcherFactory = watcherFactory
        self.weights = weights
        if config.enableSystemSettings {
            let settingsSource = SystemSettingsSearchSource(
                catalog: systemSettingsCatalog ?? MacOSSystemSettingsCatalog(),
                database: database,
                weights: weights
            )
            self.systemSettingsSource = settingsSource
            self.extraSources = [settingsSource] + extraSources
        } else {
            self.systemSettingsSource = nil
            self.extraSources = extraSources
        }
        self.primarySource = IndexedFileSearchSource(
            trigramIndex: trigramIndex,
            vectorIndex: vectorIndex,
            embedder: embedder,
            database: database,
            weights: weights,
            enableVectorSearch: config.enableVectorSearch
        )

        var roots: [String] = []
        var mappings: [(logical: String, canonical: String)] = []
        for rawRoot in config.roots {
            let normalized = Self.normalizePath(rawRoot)
            guard !normalized.isEmpty else { continue }
            roots.append(normalized)
            if let canonical = Self.canonicalPath(for: normalized), canonical != normalized {
                mappings.append((logical: normalized, canonical: canonical))
            }
        }
        self.normalizedRoots = roots
        self.rootMappings = mappings.sorted { $0.canonical.count > $1.canonical.count }
        self.normalizedExcludedPrefixes = config.excludedPathPrefixes.compactMap { raw in
            let normalized = Self.normalizePath(raw)
            guard !normalized.isEmpty else { return nil }
            let withSlash = normalized == "/" ? "/" : normalized + "/"
            return (exact: normalized, withSlash: withSlash)
        }
        self.configFingerprint = Self.computeConfigFingerprint(config: config)
    }

    deinit {
        stop()
    }

    public func registerSource(_ source: any SearchSource) {
        lock.withLock {
            extraSources.append(source)
        }
    }

    public var currentStatus: IndexStatus {
        lock.withLock { status }
    }

    public func setStatusHandler(_ handler: @escaping @Sendable (IndexStatus) -> Void) {
        let snapshot = lock.withLock { () -> IndexStatus in
            statusHandler = handler
            return status
        }
        handler(snapshot)
    }

    public func start() async {
        let generation = beginNewGeneration(cancelRescan: true)
        var cachedItems: [IndexedItem] = []
        var invalidVectorIDs: Set<Int64> = []

        do {
            let existingItems = try database.loadAllItems()
            guard isCurrent(generation) else { return }

            let validIDs = Set(existingItems.map(\.id))
            let loaded = try loadValidVectors(for: validIDs)
            guard isCurrent(generation) else { return }

            let idMap = Self.buildPathToIDMap(from: existingItems)
            invalidVectorIDs = loaded.invalidIDs

            trigramIndex.rebuild(items: existingItems)
            vectorIndex.rebuild(entries: loaded.entries)
            lock.withLock {
                pathToItemID = idMap
                lastInaccessibleRoots = []
            }
            cachedItems = existingItems
            emitStatus(.idle(totalItems: trigramIndex.count, vectorItems: vectorIndex.count))
        } catch {
            guard isCurrent(generation) else { return }
            emitStatus(.failed("Failed to load index: \(error.localizedDescription)"))
        }

        if !cachedItems.isEmpty,
           let savedEventIDString = (try? database.getMeta(Self.metaFSEventIDKey)) ?? nil,
           let savedEventID = UInt64(savedEventIDString),
           savedEventID > 0,
           let savedFingerprint = (try? database.getMeta(Self.metaConfigFingerprintKey)) ?? nil,
           savedFingerprint == configFingerprint
        {
            guard isCurrent(generation), !Task.isCancelled else { return }
            if startWatcher(sinceEventID: savedEventID, generation: generation) {
                if config.enableVectorSearch {
                    launchBackgroundEmbedding(generation: generation, seedMissingIDs: invalidVectorIDs)
                }
                emitStatus(
                    .watching(
                        totalItems: trigramIndex.count,
                        vectorItems: vectorIndex.count,
                        inaccessibleRoots: []
                    )
                )
                return
            }
        }

        await performCrawlAndSync(generation: generation)
    }

    public func reindexNow() async {
        let generation = beginNewGeneration(cancelRescan: false)
        await performCrawlAndSync(generation: generation)
    }

    public func stop() {
        let resources = lock.withLock { () -> ((any FileSystemWatcher)?, Task<Void, Never>?, Task<Void, Never>?) in
            lifecycleGeneration &+= 1
            let currentWatcher = watcher
            let currentEmbedTask = embedTask
            let currentRescanTask = rescanTask
            watcher = nil
            embedTask = nil
            rescanTask = nil
            return (currentWatcher, currentEmbedTask, currentRescanTask)
        }
        resources.0?.stop()
        resources.1?.cancel()
        resources.2?.cancel()
    }

    public func search(_ rawQuery: String, limit: Int = 25) async -> SearchResponse {
        let startNanos = DispatchTime.now().uptimeNanoseconds
        let query = ParsedQuery(rawQuery)
        let extras = lock.withLock { extraSources }

        let matches: [SearchMatch]
        if extras.isEmpty {
            matches = await primarySource.search(query: query, limit: limit)
        } else {
            let sources: [any SearchSource] = [primarySource] + extras
            let sourceResults = await withTaskGroup(of: (Int, [SearchMatch]).self) { group in
                for (index, source) in sources.enumerated() {
                    group.addTask {
                        (index, await source.search(query: query, limit: limit))
                    }
                }
                var collected: [[SearchMatch]] = Array(repeating: [], count: sources.count)
                for await (index, result) in group {
                    collected[index] = result
                }
                return collected
            }
            let nonEmptySources = sourceResults.filter { !$0.isEmpty }
            matches = nonEmptySources.count == 1
                ? HybridRanker.deduplicatePreservingOrder(nonEmptySources[0], limit: limit, kindFilter: query.kindFilter)
                : HybridRanker.merge(sourceMatches: nonEmptySources, limit: limit, kindFilter: query.kindFilter)
        }

        let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - startNanos) / 1_000_000.0
        return SearchResponse(
            query: rawQuery,
            matches: matches,
            elapsedMilliseconds: elapsedMs,
            totalIndexed: trigramIndex.count,
            vectorIndexed: vectorIndex.count
        )
    }

    public func recordSelection(query: String, item: IndexedItem) {
        recordSelection(query: query, item: item, now: Date().timeIntervalSince1970)
    }

    public func recordSelection(query: String, match: SearchMatch) {
        recordSelection(query: query, match: match, now: Date().timeIntervalSince1970)
    }

    func recordSelection(query: String, item: IndexedItem, now: Double) {
        try? database.recordSelection(
            queryPrefix: ParsedQuery(query).lowercase,
            itemPath: item.path,
            now: now
        )
    }

    func recordSelection(query: String, match: SearchMatch, now: Double) {
        let key = match.matchSource == .systemSetting
            ? match.id
            : (match.actionURL ?? match.item.path)
        try? database.recordSelection(
            queryPrefix: ParsedQuery(query).lowercase,
            itemPath: key,
            now: now
        )
    }

    public func indexItemsImmediately(_ items: [IndexedItem], embedSynchronously: Bool = false) throws {
        let saved = try database.replaceAllItems(items)
        trigramIndex.rebuild(items: saved)

        let idMap = Self.buildPathToIDMap(from: saved)
        lock.withLock {
            pathToItemID = idMap
        }

        if embedSynchronously {
            var vectorEntries: [(itemID: Int64, vector: [Float])] = []
            var invalidEmbedCount = 0
            vectorEntries.reserveCapacity(saved.count)
            for item in saved {
                let extracted = documentExtractor.extract(from: item)
                if let rawVector = embedder.embed(weightedTerms: extracted.weightedTerms),
                   let validVector = Self.validatedNormalizedVector(rawVector, expectedDimension: embedder.dimension)
                {
                    vectorEntries.append((itemID: item.id, vector: validVector))
                } else {
                    invalidEmbedCount += 1
                }
            }
            if !vectorEntries.isEmpty {
                let persistedIDs = try database.upsertVectors(vectorEntries, modelID: embedder.modelID)
                let persistedEntries = persistedIDs.count == vectorEntries.count
                    ? vectorEntries
                    : vectorEntries.filter { persistedIDs.contains($0.itemID) }
                vectorIndex.rebuild(entries: persistedEntries)
                if invalidEmbedCount == 0 && persistedIDs.count == vectorEntries.count {
                    try? database.setMeta(Self.metaEmbedderIDKey, value: embedder.modelID)
                }
            } else {
                vectorIndex.rebuild(entries: [])
                if saved.isEmpty {
                    try? database.setMeta(Self.metaEmbedderIDKey, value: embedder.modelID)
                }
            }
        } else {
            let validIDs = Set(saved.map(\.id))
            let loaded = (try? loadValidVectors(for: validIDs))?.entries ?? []
            vectorIndex.rebuild(entries: loaded)
        }

        emitStatus(.idle(totalItems: trigramIndex.count, vectorItems: vectorIndex.count))
    }

    // MARK: - Crawl & Sync

    private func beginNewGeneration(cancelRescan: Bool) -> UInt64 {
        let resources = lock.withLock { () -> (UInt64, (any FileSystemWatcher)?, Task<Void, Never>?, Task<Void, Never>?) in
            lifecycleGeneration &+= 1
            let generation = lifecycleGeneration
            let oldWatcher = watcher
            let oldEmbed = embedTask
            let oldRescan = cancelRescan ? rescanTask : nil
            watcher = nil
            embedTask = nil
            if cancelRescan {
                rescanTask = nil
            }
            return (generation, oldWatcher, oldEmbed, oldRescan)
        }
        resources.1?.stop()
        resources.2?.cancel()
        resources.3?.cancel()
        return resources.0
    }

    private func isCurrent(_ generation: UInt64) -> Bool {
        lock.withLock { lifecycleGeneration == generation }
    }

    private func emitStatus(_ newStatus: IndexStatus) {
        let handler = lock.withLock { () -> (@Sendable (IndexStatus) -> Void)? in
            status = newStatus
            return statusHandler
        }
        handler?(newStatus)
    }

    private func performCrawlAndSync(generation: UInt64) async {
        guard isCurrent(generation), !Task.isCancelled else { return }

        let preCrawlEventID = watcherFactory.currentEventID()
        emitStatus(.crawling(discovered: 0))

        let activeCrawler = self.crawler
        let onProgress: @Sendable (Int) -> Void = { [weak self] discovered in
            guard let self, self.isCurrent(generation) else { return }
            self.emitStatus(.crawling(discovered: discovered))
        }
        let shouldCancel: @Sendable () -> Bool = { [weak self] in
            Task.isCancelled || self?.isCurrent(generation) != true
        }
        let crawlTask = Task.detached(priority: .utility) { () -> CrawlResult in
            activeCrawler.crawl(onProgress: onProgress, shouldCancel: shouldCancel)
        }

        let crawlResult = await withTaskCancellationHandler {
            await crawlTask.value
        } onCancel: {
            crawlTask.cancel()
        }

        guard isCurrent(generation), !Task.isCancelled else { return }

        // Serialize the full-sync DB + index swap on `eventQueue` against incremental FSEvents batches.
        let syncOutcome: Result<Set<Int64>, Error>? = await withCheckedContinuation { continuation in
            eventQueue.async { [weak self] in
                guard let self, self.isCurrent(generation) else {
                    continuation.resume(returning: nil)
                    return
                }

                do {
                    let syncedItems = try self.database.replaceAllItems(crawlResult.items)
                    guard self.isCurrent(generation) else {
                        continuation.resume(returning: nil)
                        return
                    }

                    // Load and validate vectors before rebuilding `trigramIndex` so any DB error
                    // leaves in-memory indexes consistent and invalid cached rows get re-embedded.
                    let validIDs = Set(syncedItems.map(\.id))
                    let loaded = try self.loadValidVectors(for: validIDs)
                    guard self.isCurrent(generation) else {
                        continuation.resume(returning: nil)
                        return
                    }

                    try self.database.setMeta(Self.metaFSEventIDKey, value: String(preCrawlEventID))
                    try self.database.setMeta(Self.metaConfigFingerprintKey, value: self.configFingerprint)
                    if loaded.invalidIDs.isEmpty {
                        try self.database.setMeta(Self.metaEmbedderIDKey, value: self.embedder.modelID)
                    }

                    let idMap = Self.buildPathToIDMap(from: syncedItems)

                    self.trigramIndex.rebuild(items: syncedItems)
                    self.vectorIndex.rebuild(entries: loaded.entries)
                    self.lock.withLock {
                        self.pathToItemID = idMap
                        self.lastInaccessibleRoots = crawlResult.inaccessibleRoots
                    }
                    continuation.resume(returning: .success(loaded.invalidIDs))
                } catch {
                    continuation.resume(returning: .failure(error))
                }
            }
        }

        let invalidVectorIDs: Set<Int64>
        switch syncOutcome {
        case let .success(invalid):
            invalidVectorIDs = invalid
        case let .failure(error):
            guard isCurrent(generation) else { return }
            emitStatus(.failed("Failed to sync index: \(error.localizedDescription)"))
            return
        case nil:
            return
        }

        guard isCurrent(generation), !Task.isCancelled else { return }

        let watcherStarted = startWatcher(sinceEventID: preCrawlEventID, generation: generation)

        if config.enableVectorSearch {
            launchBackgroundEmbedding(generation: generation, seedMissingIDs: invalidVectorIDs)
        }

        if watcherStarted {
            emitStatus(
                .watching(
                    totalItems: trigramIndex.count,
                    vectorItems: vectorIndex.count,
                    inaccessibleRoots: crawlResult.inaccessibleRoots
                )
            )
        } else {
            emitStatus(.failed("Failed to start filesystem watcher."))
        }
    }

    private func startWatcher(sinceEventID: UInt64, generation: UInt64) -> Bool {
        let newWatcher = watcherFactory.makeWatcher(
            roots: config.roots,
            sinceEventID: sinceEventID,
            latency: 0.35
        ) { [weak self] batch in
            guard let self else { return }
            self.eventQueue.async {
                self.handleFileSystemBatch(batch, generation: generation)
            }
        }

        guard isCurrent(generation) else { return false }
        guard newWatcher.start() else { return false }

        let installed = lock.withLock { () -> Bool in
            guard lifecycleGeneration == generation else { return false }
            watcher = newWatcher
            return true
        }
        if !installed {
            newWatcher.stop()
            return false
        }
        return true
    }

    // MARK: - Incremental FSEvents Updates

    private func handleFileSystemBatch(_ batch: FileSystemBatch, generation: UInt64) {
        guard isCurrent(generation) else { return }

        if batch.requiresFullRescan {
            triggerFullRescan(generation: generation)
            return
        }

        var didMutate = false

        let rescanDirs = pruneNestedDirectories(
            batch.rescanDirectoryPaths.map(logicalPath(for:))
        )
        for dirPath in rescanDirs {
            guard isCurrent(generation) else { return }
            rescanDirectory(dirPath, generation: generation)
            didMutate = true
        }

        var pathsToDelete: [String] = []
        var itemsToUpsert: [IndexedItem] = []

        for rawPath in batch.changedPaths {
            guard isCurrent(generation) else { return }
            let mapped = logicalPath(for: rawPath)
            if isCovered(mapped, byDirectories: rescanDirs) {
                continue
            }

            switch evaluatePath(mapped) {
            case .ignore:
                continue
            case let .remove(path):
                pathsToDelete.append(path)
            case let .upsert(item):
                itemsToUpsert.append(item)
            }
        }

        if !pathsToDelete.isEmpty {
            guard isCurrent(generation) else { return }
            let uniqueDeletes = Array(Set(pathsToDelete))
            try? database.deleteItems(paths: uniqueDeletes)
            guard isCurrent(generation) else { return }
            var removedIDs: [Int64] = []
            lock.withLock {
                for path in uniqueDeletes {
                    if let removedID = pathToItemID.removeValue(forKey: path) {
                        removedIDs.append(removedID)
                    }
                }
            }
            for path in uniqueDeletes {
                trigramIndex.remove(path: path)
            }
            if !removedIDs.isEmpty {
                vectorIndex.removeBatch(removedIDs)
            }
            didMutate = true
        }

        if !itemsToUpsert.isEmpty {
            guard isCurrent(generation) else { return }
            let cappedItems = filterForMaxIndexedItems(itemsToUpsert)
            if !cappedItems.isEmpty,
               let saved = try? database.upsertItems(cappedItems),
               !saved.isEmpty
            {
                guard isCurrent(generation) else { return }
                upsertIntoIndexes(saved, generation: generation)
                didMutate = true
            }
        }

        if batch.latestEventID > 0, isCurrent(generation) {
            try? database.setMeta(Self.metaFSEventIDKey, value: String(batch.latestEventID))
        }

        if didMutate, isCurrent(generation) {
            let inaccessible = lock.withLock { lastInaccessibleRoots }
            emitStatus(
                .watching(
                    totalItems: trigramIndex.count,
                    vectorItems: vectorIndex.count,
                    inaccessibleRoots: inaccessible
                )
            )
        }
    }

    private func triggerFullRescan(generation: UInt64) {
        lock.withLock {
            guard lifecycleGeneration == generation, rescanTask == nil else { return }
            rescanTaskID &+= 1
            let taskID = rescanTaskID
            rescanTask = Task.detached(priority: .utility) { [weak self] in
                guard let self else { return }
                await self.reindexNow()
                self.lock.withLock {
                    if self.rescanTaskID == taskID {
                        self.rescanTask = nil
                    }
                }
            }
        }
    }

    private func rescanDirectory(_ dirPath: String, generation: UInt64) {
        guard isCurrent(generation) else { return }
        let normalized = Self.normalizePath(dirPath)
        guard !normalized.isEmpty else { return }

        let prefixWithSlash = normalized == "/" ? "/" : normalized + "/"
        let isConfiguredRoot = normalizedRoots.contains(normalized)
        let isAppRoot = isAppBundleRoot(normalized)

        // Delete existing subtree from SQLite without wiping nested roots under a `.app` root.
        if isAppRoot {
            guard isCurrent(generation) else { return }
            try? database.deleteItems(paths: [normalized])
        } else {
            try? database.deleteItems(withPathPrefix: prefixWithSlash)
            if !isConfiguredRoot {
                guard isCurrent(generation) else { return }
                try? database.deleteItems(paths: [normalized])
            }
        }

        guard isCurrent(generation) else { return }

        // Remove matching entries from in-memory trigram and vector indexes.
        var removedPaths: [String] = []
        var removedIDs: [Int64] = []
        lock.withLock {
            for (path, id) in pathToItemID {
                let matches = isAppRoot
                    ? (path == normalized)
                    : (path.hasPrefix(prefixWithSlash) || (!isConfiguredRoot && path == normalized))
                if matches {
                    removedPaths.append(path)
                    removedIDs.append(id)
                }
            }
            for path in removedPaths {
                pathToItemID.removeValue(forKey: path)
            }
        }
        for path in removedPaths {
            trigramIndex.remove(path: path)
        }
        if !removedIDs.isEmpty {
            vectorIndex.removeBatch(removedIDs)
        }

        guard isCurrent(generation) else { return }

        // Check whether the directory itself is still present and within configured bounds.
        guard let root = matchingRoot(for: normalized) else { return }
        guard !isPathExcluded(normalized) else { return }
        guard !hasExcludedOrOpaqueAncestor(path: normalized, root: root, includeSelf: false) else {
            return
        }

        guard let selfItem = crawler.statItem(at: normalized) else { return }

        let relativeDepth = relativeDepthFromRoot(path: normalized, root: root)
        let isDirectory = selfItem.kind == .folder || selfItem.kind == .application

        guard !isExcluded(path: normalized, isDirectory: isDirectory) else { return }

        var itemsToUpsert: [IndexedItem] = []

        if !isConfiguredRoot || isAppRoot {
            switch evaluatePath(normalized) {
            case let .upsert(selfEvaluated):
                itemsToUpsert.append(selfEvaluated)
            case .remove, .ignore:
                break
            }
        }

        let dirName = Self.lastPathComponent(of: normalized)
        let dirExt = Self.lowercaseExtension(of: dirName)
        let isOpaque = Self.opaqueBundleExtensions.contains(dirExt)

        if selfItem.kind == .folder && !isOpaque && !isDirectoryExcluded(name: dirName, path: normalized) {
            let remainingDepth: Int?
            if isConfiguredRoot {
                remainingDepth = config.maxDepth
            } else if let relativeDepth {
                let nextDepth = config.maxDepth - (relativeDepth + 1)
                remainingDepth = nextDepth >= 0 ? nextDepth : nil
            } else {
                remainingDepth = nil
            }

            if let remainingDepth {
                let crawled = crawler.crawlDirectory(
                    at: normalized,
                    maxDepth: remainingDepth,
                    shouldCancel: { [weak self] in self?.isCurrent(generation) != true }
                )
                itemsToUpsert.append(contentsOf: crawled)
            }
        }

        guard isCurrent(generation), !itemsToUpsert.isEmpty else { return }

        let cappedItems = filterForMaxIndexedItems(itemsToUpsert)
        guard !cappedItems.isEmpty else { return }

        if let saved = try? database.upsertItems(cappedItems), !saved.isEmpty {
            guard isCurrent(generation) else { return }
            upsertIntoIndexes(saved, generation: generation)
        }
    }

    private func filterForMaxIndexedItems(_ items: [IndexedItem]) -> [IndexedItem] {
        let maxItems = config.maxIndexedItems
        guard maxItems > 0 else { return [] }

        var deduped: [String: IndexedItem] = [:]
        deduped.reserveCapacity(items.count)
        for item in items {
            deduped[item.path] = item
        }

        return lock.withLock {
            var currentCount = pathToItemID.count
            var allowed: [IndexedItem] = []
            allowed.reserveCapacity(deduped.count)
            for item in deduped.values {
                if pathToItemID[item.path] != nil {
                    allowed.append(item)
                } else if currentCount < maxItems {
                    allowed.append(item)
                    currentCount += 1
                }
            }
            return allowed
        }
    }

    private func upsertIntoIndexes(_ saved: [IndexedItem], generation: UInt64) {
        guard isCurrent(generation) else { return }

        for item in saved {
            trigramIndex.upsert(item: item)
        }
        lock.withLock {
            for item in saved {
                pathToItemID[item.path] = item.id
            }
        }

        guard config.enableVectorSearch else {
            vectorIndex.removeBatch(saved.map(\.id))
            return
        }

        var vectorEntries: [(itemID: Int64, vector: [Float])] = []
        var staleIDs: [Int64] = []
        vectorEntries.reserveCapacity(saved.count)
        for item in saved {
            let extracted = documentExtractor.extract(from: item)
            if let rawVector = embedder.embed(weightedTerms: extracted.weightedTerms),
               let validVector = Self.validatedNormalizedVector(rawVector, expectedDimension: embedder.dimension)
            {
                vectorEntries.append((itemID: item.id, vector: validVector))
            } else {
                staleIDs.append(item.id)
            }
        }
        if !staleIDs.isEmpty {
            vectorIndex.removeBatch(staleIDs)
        }
        if !vectorEntries.isEmpty {
            guard isCurrent(generation) else { return }
            do {
                let persistedIDs = try database.upsertVectors(vectorEntries, modelID: embedder.modelID)
                guard isCurrent(generation) else { return }
                let persistedEntries = persistedIDs.count == vectorEntries.count
                    ? vectorEntries
                    : vectorEntries.filter { persistedIDs.contains($0.itemID) }
                if !persistedEntries.isEmpty {
                    vectorIndex.upsertBatch(persistedEntries)
                }
                if persistedIDs.count < vectorEntries.count {
                    let unpersistedIDs = vectorEntries.compactMap {
                        persistedIDs.contains($0.itemID) ? nil : $0.itemID
                    }
                    if !unpersistedIDs.isEmpty {
                        vectorIndex.removeBatch(unpersistedIDs)
                    }
                }
            } catch {
                vectorIndex.removeBatch(vectorEntries.map(\.itemID))
            }
        }
    }

    // MARK: - Background Embedding

    private func loadValidVectors(
        for validIDs: Set<Int64>
    ) throws -> (entries: [(itemID: Int64, vector: [Float])], invalidIDs: Set<Int64>) {
        let loaded = try database.loadVectors(modelID: embedder.modelID, dimension: embedder.dimension)
        var entries: [(itemID: Int64, vector: [Float])] = []
        entries.reserveCapacity(loaded.count)
        var validLoadedIDs = Set<Int64>()
        validLoadedIDs.reserveCapacity(loaded.count)
        for entry in loaded where validIDs.contains(entry.itemID) {
            if let norm = Self.validatedNormalizedVector(entry.vector, expectedDimension: embedder.dimension) {
                entries.append((itemID: entry.itemID, vector: norm))
                validLoadedIDs.insert(entry.itemID)
            }
        }
        return (entries, validIDs.subtracting(validLoadedIDs))
    }

    private func launchBackgroundEmbedding(generation: UInt64, seedMissingIDs: Set<Int64> = []) {
        let task = Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            guard !Task.isCancelled, self.isCurrent(generation) else { return }

            let dbMissing = (try? self.database.itemIDsMissingVectors(
                modelID: self.embedder.modelID
            )) ?? []
            let missingIDs = Array(seedMissingIDs.union(dbMissing)).sorted()
            guard !missingIDs.isEmpty else { return }

            self.vectorIndex.reserveCapacity(minimumRows: self.trigramIndex.count)

            let total = missingIDs.count
            var completed = 0
            var hadInvalidVector = false
            self.emitStatus(.embedding(completed: 0, total: total))

            var index = 0
            while index < total {
                guard !Task.isCancelled, self.isCurrent(generation) else { return }

                let end = min(index + Self.embeddingBatchSize, total)
                let batchIDs = Array(missingIDs[index..<end])
                let resolvedItems = self.trigramIndex.items(forIDs: batchIDs)
                var batchVectors: [(itemID: Int64, vector: [Float])] = []
                batchVectors.reserveCapacity(batchIDs.count)

                for itemID in batchIDs {
                    guard let item = resolvedItems[itemID] else {
                        hadInvalidVector = true
                        continue
                    }
                    let extracted = self.documentExtractor.extract(from: item)
                    if let rawVector = self.embedder.embed(weightedTerms: extracted.weightedTerms),
                       let validVector = Self.validatedNormalizedVector(
                           rawVector,
                           expectedDimension: self.embedder.dimension
                       )
                    {
                        batchVectors.append((itemID: itemID, vector: validVector))
                    } else {
                        hadInvalidVector = true
                    }
                }

                guard !Task.isCancelled, self.isCurrent(generation) else { return }

                if !batchVectors.isEmpty {
                    do {
                        let persistedIDs = try self.database.upsertVectors(
                            batchVectors,
                            modelID: self.embedder.modelID
                        )
                        guard !Task.isCancelled, self.isCurrent(generation) else { return }
                        if persistedIDs.count != batchVectors.count {
                            hadInvalidVector = true
                        }
                        let persistedEntries = persistedIDs.count == batchVectors.count
                            ? batchVectors
                            : batchVectors.filter { persistedIDs.contains($0.itemID) }
                        if !persistedEntries.isEmpty {
                            self.vectorIndex.upsertBatch(persistedEntries)
                        }
                    } catch {
                        hadInvalidVector = true
                    }
                }

                completed = end
                index = end
                self.emitStatus(.embedding(completed: completed, total: total))

                await Task.yield()
            }

            guard !Task.isCancelled, self.isCurrent(generation) else { return }
            if !hadInvalidVector,
               let remaining = try? self.database.itemIDsMissingVectors(modelID: self.embedder.modelID),
               remaining.isEmpty
            {
                try? self.database.setMeta(Self.metaEmbedderIDKey, value: self.embedder.modelID)
            }
            let (isWatching, inaccessible) = self.lock.withLock {
                (self.watcher != nil, self.lastInaccessibleRoots)
            }
            if isWatching {
                self.emitStatus(
                    .watching(
                        totalItems: self.trigramIndex.count,
                        vectorItems: self.vectorIndex.count,
                        inaccessibleRoots: inaccessible
                    )
                )
            }
        }

        let previous = lock.withLock { () -> Task<Void, Never>? in
            guard lifecycleGeneration == generation else { return task }
            let old = embedTask
            embedTask = task
            return old
        }
        previous?.cancel()
    }

    // MARK: - Path Evaluation Helpers

    private enum PathEvaluation {
        case ignore
        case remove(String)
        case upsert(IndexedItem)
    }

    private func evaluatePath(_ rawPath: String) -> PathEvaluation {
        let normalized = Self.normalizePath(rawPath)
        guard !normalized.isEmpty else { return .ignore }
        guard let root = matchingRoot(for: normalized) else { return .ignore }

        // Never treat a directory root itself as a removable/indexed entry.
        let rootExt = Self.lowercaseExtension(of: Self.lastPathComponent(of: root))
        if normalized == root && rootExt != "app" {
            return .ignore
        }

        let name = Self.lastPathComponent(of: normalized)
        if Self.ignoredEntryNames.contains(name) || isPathExcluded(normalized) {
            return .remove(normalized)
        }

        if hasExcludedOrOpaqueAncestor(path: normalized, root: root, includeSelf: false) {
            return .remove(normalized)
        }

        if normalized != root,
           let depth = relativeDepthFromRoot(path: normalized, root: root),
           depth > config.maxDepth
        {
            return .remove(normalized)
        }

        guard let item = crawler.statItem(at: normalized) else {
            return .remove(normalized)
        }
        return .upsert(item)
    }

    private func logicalPath(for rawPath: String) -> String {
        let normalized = Self.normalizePath(rawPath)
        for mapping in rootMappings {
            if normalized == mapping.canonical {
                return mapping.logical
            }
            let prefix = mapping.canonical == "/" ? "/" : mapping.canonical + "/"
            if normalized.hasPrefix(prefix) {
                let suffix = normalized.dropFirst(mapping.canonical.count)
                return mapping.logical + suffix
            }
        }
        return normalized
    }

    private func matchingRoot(for normalizedPath: String) -> String? {
        var best: String?
        for root in normalizedRoots {
            let matches: Bool
            if root == "/" {
                matches = normalizedPath.hasPrefix("/")
            } else {
                matches = normalizedPath == root || normalizedPath.hasPrefix(root + "/")
            }
            if matches, (best?.count ?? -1) < root.count {
                best = root
            }
        }
        return best
    }

    private func isExcluded(path: String, isDirectory: Bool) -> Bool {
        if isPathExcluded(path) {
            return true
        }
        if isDirectory && isDirectoryExcluded(name: Self.lastPathComponent(of: path), path: path) {
            return true
        }
        return false
    }

    private func isDirectoryExcluded(name: String, path: String) -> Bool {
        if config.excludedDirectoryNames.contains(name) {
            return true
        }
        guard config.skipHiddenDirectories, APFSCrawler.isHiddenDirectoryName(name) else {
            return false
        }
        return !normalizedRoots.contains(path)
    }

    private func isPathExcluded(_ normalizedPath: String) -> Bool {
        for prefix in normalizedExcludedPrefixes {
            if normalizedPath == prefix.exact || normalizedPath.hasPrefix(prefix.withSlash) {
                return true
            }
        }
        return false
    }

    private func hasExcludedOrOpaqueAncestor(path: String, root: String, includeSelf: Bool) -> Bool {
        guard path != root else { return false }
        let startIndex = root == "/" ? path.index(after: path.startIndex) : path.index(path.startIndex, offsetBy: root.count + 1)
        let components = path[startIndex...].split(separator: "/").map(String.init)
        let limit = includeSelf ? components.count : max(0, components.count - 1)
        for idx in 0..<limit {
            let component = components[idx]
            if config.excludedDirectoryNames.contains(component) {
                return true
            }
            if config.skipHiddenDirectories && APFSCrawler.isHiddenDirectoryName(component) {
                return true
            }
            let ext = Self.lowercaseExtension(of: component)
            if Self.opaqueBundleExtensions.contains(ext) {
                return true
            }
        }
        return false
    }

    private func relativeDepthFromRoot(path: String, root: String) -> Int? {
        guard path != root else { return nil }
        let prefixCount = root == "/" ? 1 : root.count + 1
        guard path.count > prefixCount else { return nil }
        let relative = path[path.index(path.startIndex, offsetBy: prefixCount)...]
        let componentCount = relative.split(separator: "/").count
        return componentCount > 0 ? componentCount - 1 : nil
    }

    private func pruneNestedDirectories(_ paths: [String]) -> [String] {
        let uniqueSorted = Array(Set(paths.map(Self.normalizePath).filter { !$0.isEmpty }))
            .sorted { $0.count < $1.count }
        var kept: [String] = []
        for path in uniqueSorted {
            if isCovered(path, byDirectories: kept) {
                continue
            }
            kept.append(path)
        }
        return kept
    }

    private func isAppBundleRoot(_ normalizedPath: String) -> Bool {
        normalizedRoots.contains(normalizedPath)
            && Self.lowercaseExtension(of: Self.lastPathComponent(of: normalizedPath)) == "app"
    }

    private func isCovered(_ path: String, byDirectories dirs: [String]) -> Bool {
        for dir in dirs {
            if path == dir {
                return true
            }
            if isAppBundleRoot(dir) {
                continue
            }
            let prefix = dir == "/" ? "/" : dir + "/"
            if path.hasPrefix(prefix) {
                return true
            }
        }
        return false
    }

    private static func computeConfigFingerprint(config: SearchConfig) -> String {
        struct Payload: Encodable {
            let roots: [String]
            let excludedDirectoryNames: [String]
            let excludedPathPrefixes: [String]
            let maxDepth: Int
            let maxIndexedItems: Int
            let skipHiddenDirectories: Bool
        }
        let payload = Payload(
            roots: config.roots,
            excludedDirectoryNames: config.excludedDirectoryNames.sorted(),
            excludedPathPrefixes: config.excludedPathPrefixes.sorted(),
            maxDepth: config.maxDepth,
            maxIndexedItems: config.maxIndexedItems,
            skipHiddenDirectories: config.skipHiddenDirectories
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(payload),
           let encoded = String(data: data, encoding: .utf8)
        {
            return encoded
        }
        return [
            config.roots.joined(separator: "\0"),
            config.excludedDirectoryNames.sorted().joined(separator: "\0"),
            config.excludedPathPrefixes.sorted().joined(separator: "\0"),
            String(config.maxDepth),
            String(config.maxIndexedItems),
            String(config.skipHiddenDirectories),
        ].joined(separator: "\u{1}")
    }

    static func validatedNormalizedVector(_ vector: [Float], expectedDimension: Int) -> [Float]? {
        VectorIndex.normalizedVector(vector, expectedDimension: expectedDimension)
    }

    private static func buildPathToIDMap(from items: [IndexedItem]) -> [String: Int64] {
        var map: [String: Int64] = [:]
        map.reserveCapacity(items.count)
        for item in items {
            map[item.path] = item.id
        }
        return map
    }

    private static func normalizePath(_ path: String) -> String {
        guard !path.isEmpty else { return "" }
        var end = path.endIndex
        while end > path.index(after: path.startIndex) && path[path.index(before: end)] == "/" {
            end = path.index(before: end)
        }
        return String(path[path.startIndex..<end])
    }

    private static func canonicalPath(for path: String) -> String? {
        guard let resolved = realpath(path, nil) else {
            return nil
        }
        defer { free(resolved) }
        return normalizePath(String(cString: resolved))
    }

    private static func lastPathComponent(of path: String) -> String {
        guard !path.isEmpty, path != "/" else { return "" }
        guard let slashIndex = path.lastIndex(of: "/") else {
            return path
        }
        let nameStart = path.index(after: slashIndex)
        guard nameStart < path.endIndex else { return "" }
        return String(path[nameStart...])
    }

    private static func parentDirectory(of path: String) -> String {
        guard !path.isEmpty, path != "/" else { return "" }
        guard let slashIndex = path.lastIndex(of: "/") else {
            return ""
        }
        if slashIndex == path.startIndex {
            return "/"
        }
        return String(path[path.startIndex..<slashIndex])
    }

    private static func lowercaseExtension(of name: String) -> String {
        guard let dotIndex = name.lastIndex(of: "."), dotIndex > name.startIndex else {
            return ""
        }
        let extStart = name.index(after: dotIndex)
        guard extStart < name.endIndex else {
            return ""
        }
        return name[extStart...].lowercased()
    }
}
