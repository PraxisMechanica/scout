import Foundation

/// Deterministic in-memory filesystem adapter implementing both ``FileSystemCrawler``
/// and ``FileSystemWatcherFactory`` for fast, isolated, CI-safe testing.
public final class InMemoryFileSystem: FileSystemCrawler, FileSystemWatcherFactory, @unchecked Sendable {
    public struct Entry: Sendable, Hashable {
        public let path: String
        public let name: String
        public let kind: ItemKind
        public let modifiedAt: Double
        public let size: Int64

        public init(
            path: String,
            name: String? = nil,
            kind: ItemKind,
            modifiedAt: Double = 1_765_000_000,
            size: Int64 = 0
        ) {
            let normalized = APFSCrawler.normalizePath(path)
            self.path = normalized
            self.name = name ?? APFSCrawler.lastPathComponent(of: normalized)
            self.kind = kind
            self.modifiedAt = modifiedAt
            self.size = kind == .file ? max(0, size) : 0
        }
    }

    private struct EventRecord: Sendable {
        let batch: FileSystemBatch
    }

    private final class WeakWatcherBox: @unchecked Sendable {
        weak var watcher: InMemoryFileSystemWatcher?

        init(_ watcher: InMemoryFileSystemWatcher) {
            self.watcher = watcher
        }
    }

    private static let progressInterval = 2_000
    private static let maxEventHistory = 1_024

    private let config: SearchConfig
    private let normalizedRootSet: Set<String>
    private let normalizedExcludedPrefixes: [(exact: String, withSlash: String)]
    private let lock = NSLock()

    // State guarded by `lock`.
    private var entries: [String: Entry] = [:]
    private var inaccessibleRoots: Set<String> = []
    private var eventID: UInt64 = 0
    private var crawlCalls: Int = 0
    private var eventHistory: [EventRecord] = []
    private var watchers: [ObjectIdentifier: WeakWatcherBox] = [:]

    public var crawlCallCount: Int {
        lock.withLock { crawlCalls }
    }

    public init(
        config: SearchConfig,
        initialEntries: [Entry] = [],
        inaccessibleRoots: Set<String> = []
    ) {
        self.config = config
        self.normalizedRootSet = Set(
            config.roots
                .map(APFSCrawler.normalizePath)
                .filter { !$0.isEmpty }
        )
        self.normalizedExcludedPrefixes = APFSCrawler.normalizeExcludedPrefixes(config.excludedPathPrefixes)
        self.inaccessibleRoots = Set(
            inaccessibleRoots
                .map(APFSCrawler.normalizePath)
                .filter { !$0.isEmpty }
        )

        for entry in initialEntries {
            insertEntryLocked(entry)
        }
    }

    // MARK: - FileSystemCrawler

    public func crawl(
        onProgress: (@Sendable (Int) -> Void)? = nil,
        shouldCancel: (@Sendable () -> Bool)? = nil
    ) -> CrawlResult {
        lock.withLock {
            crawlCalls += 1
        }
        let startNanos = DispatchTime.now().uptimeNanoseconds

        guard config.maxIndexedItems > 0, shouldCancel?() != true else {
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - startNanos) / 1_000_000.0
            return CrawlResult(items: [], inaccessibleRoots: [], elapsedMilliseconds: elapsed)
        }

        let snapshot = takeSnapshot()

        var items: [IndexedItem] = []
        items.reserveCapacity(min(config.maxIndexedItems, snapshot.entries.count))
        var seenItemPaths: Set<String> = []
        var visitedDirs: Set<String> = []
        var deniedRoots: [String] = []
        var deniedRootSet: Set<String> = []
        var queue: [(path: String, depth: Int)] = []

        for rawRoot in config.roots {
            if shouldCancel?() == true {
                break
            }
            let normalizedRoot = APFSCrawler.normalizePath(rawRoot)
            guard !normalizedRoot.isEmpty else { continue }
            guard !APFSCrawler.isPathExcluded(normalizedRoot, prefixes: normalizedExcludedPrefixes) else {
                continue
            }

            if snapshot.inaccessibleRoots.contains(normalizedRoot) {
                if deniedRootSet.insert(normalizedRoot).inserted {
                    deniedRoots.append(normalizedRoot)
                }
                continue
            }

            let rootExt = APFSCrawler.lowercaseExtension(of: APFSCrawler.lastPathComponent(of: normalizedRoot))
            if rootExt == "app" {
                if let entry = snapshot.entries[normalizedRoot], entry.kind == .application {
                    let appItem = makeItem(for: entry)
                    if seenItemPaths.insert(appItem.path).inserted {
                        items.append(appItem)
                        if items.count % Self.progressInterval == 0 {
                            onProgress?(items.count)
                        }
                        if items.count >= config.maxIndexedItems {
                            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - startNanos) / 1_000_000.0
                            return CrawlResult(
                                items: items,
                                inaccessibleRoots: deniedRoots,
                                elapsedMilliseconds: elapsed
                            )
                        }
                    }
                }
                continue
            }

            guard snapshot.entries[normalizedRoot]?.kind == .folder || snapshot.childrenByParent[normalizedRoot] != nil else {
                continue
            }

            if visitedDirs.insert(normalizedRoot).inserted {
                queue.append((path: normalizedRoot, depth: 0))
            }
        }

        drainQueue(
            queue: &queue,
            maxDepth: max(0, config.maxDepth),
            snapshot: snapshot,
            items: &items,
            seenItemPaths: &seenItemPaths,
            visitedDirs: &visitedDirs,
            inaccessibleRoots: &deniedRoots,
            inaccessibleRootSet: &deniedRootSet,
            onProgress: onProgress,
            shouldCancel: shouldCancel
        )

        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - startNanos) / 1_000_000.0
        return CrawlResult(
            items: items,
            inaccessibleRoots: deniedRoots,
            elapsedMilliseconds: elapsed
        )
    }

    public func crawlDirectory(
        at path: String,
        maxDepth: Int? = nil,
        shouldCancel: (@Sendable () -> Bool)? = nil
    ) -> [IndexedItem] {
        guard config.maxIndexedItems > 0, shouldCancel?() != true else { return [] }

        let resolvedMaxDepth = maxDepth ?? config.maxDepth
        guard resolvedMaxDepth >= 0 else { return [] }

        let normalizedRoot = APFSCrawler.normalizePath(path)
        guard !normalizedRoot.isEmpty else { return [] }
        guard !APFSCrawler.isPathExcluded(normalizedRoot, prefixes: normalizedExcludedPrefixes) else {
            return []
        }

        let snapshot = takeSnapshot()
        guard !snapshot.inaccessibleRoots.contains(normalizedRoot) else { return [] }

        let rootExt = APFSCrawler.lowercaseExtension(of: APFSCrawler.lastPathComponent(of: normalizedRoot))
        if rootExt == "app" {
            if let entry = snapshot.entries[normalizedRoot], entry.kind == .application {
                return [makeItem(for: entry)]
            }
            return []
        }

        guard snapshot.entries[normalizedRoot]?.kind == .folder || snapshot.childrenByParent[normalizedRoot] != nil else {
            return []
        }

        var items: [IndexedItem] = []
        var seenItemPaths: Set<String> = []
        var visitedDirs: Set<String> = [normalizedRoot]
        var deniedRoots: [String] = []
        var deniedRootSet: Set<String> = []
        var queue: [(path: String, depth: Int)] = [(path: normalizedRoot, depth: 0)]

        drainQueue(
            queue: &queue,
            maxDepth: resolvedMaxDepth,
            snapshot: snapshot,
            items: &items,
            seenItemPaths: &seenItemPaths,
            visitedDirs: &visitedDirs,
            inaccessibleRoots: &deniedRoots,
            inaccessibleRootSet: &deniedRootSet,
            onProgress: nil,
            shouldCancel: shouldCancel
        )

        return items
    }

    public func statItem(at path: String) -> IndexedItem? {
        let normalized = APFSCrawler.normalizePath(path)
        guard !normalized.isEmpty else { return nil }

        let name = APFSCrawler.lastPathComponent(of: normalized)
        guard !name.isEmpty, !APFSCrawler.ignoredEntryNames.contains(name) else {
            return nil
        }
        guard !APFSCrawler.isPathExcluded(normalized, prefixes: normalizedExcludedPrefixes) else {
            return nil
        }

        guard let entry = lock.withLock({ entries[normalized] }) else {
            return nil
        }

        if entry.kind == .folder && isSkippedDirectory(name: entry.name, path: normalized) {
            return nil
        }

        return makeItem(for: entry)
    }

    // MARK: - FileSystemWatcherFactory

    public func currentEventID() -> UInt64 {
        lock.withLock { eventID }
    }

    public func makeWatcher(
        roots: [String],
        sinceEventID: UInt64?,
        latency: TimeInterval,
        onBatch: @escaping @Sendable (FileSystemBatch) -> Void
    ) -> any FileSystemWatcher {
        _ = latency
        return InMemoryFileSystemWatcher(
            fileSystem: self,
            roots: roots,
            sinceEventID: sinceEventID,
            onBatch: onBatch
        )
    }

    // MARK: - Deterministic Mutation API

    public func addApplication(
        at path: String,
        name: String? = nil,
        modifiedAt: Double = 1_765_000_000
    ) {
        let normalized = APFSCrawler.normalizePath(path)
        guard !normalized.isEmpty else { return }

        let derivedName = APFSCrawler.lastPathComponent(of: normalized)
        let entryName = name ?? derivedName
        let entry = Entry(
            path: normalized,
            name: entryName,
            kind: .application,
            modifiedAt: modifiedAt,
            size: 0
        )

        let dispatch = lock.withLock { () -> (FileSystemBatch, [InMemoryFileSystemWatcher]) in
            insertEntryLocked(entry)
            return recordBatchLocked(changedPaths: [normalized])
        }
        notify(dispatch.1, batch: dispatch.0)
    }

    public func addFolder(
        at path: String,
        modifiedAt: Double = 1_765_000_000
    ) {
        let normalized = APFSCrawler.normalizePath(path)
        guard !normalized.isEmpty else { return }

        let entry = Entry(
            path: normalized,
            kind: .folder,
            modifiedAt: modifiedAt,
            size: 0
        )

        let dispatch = lock.withLock { () -> (FileSystemBatch, [InMemoryFileSystemWatcher]) in
            insertEntryLocked(entry)
            return recordBatchLocked(changedPaths: [normalized])
        }
        notify(dispatch.1, batch: dispatch.0)
    }

    public func addFile(
        at path: String,
        size: Int64 = 1024,
        modifiedAt: Double = 1_765_000_000
    ) {
        let normalized = APFSCrawler.normalizePath(path)
        guard !normalized.isEmpty else { return }

        let entry = Entry(
            path: normalized,
            kind: .file,
            modifiedAt: modifiedAt,
            size: max(0, size)
        )

        let dispatch = lock.withLock { () -> (FileSystemBatch, [InMemoryFileSystemWatcher]) in
            insertEntryLocked(entry)
            return recordBatchLocked(changedPaths: [normalized])
        }
        notify(dispatch.1, batch: dispatch.0)
    }

    public func updateFile(
        at path: String,
        size: Int64,
        modifiedAt: Double
    ) {
        let normalized = APFSCrawler.normalizePath(path)
        guard !normalized.isEmpty else { return }

        let dispatch = lock.withLock { () -> (FileSystemBatch, [InMemoryFileSystemWatcher])? in
            guard let existing = entries[normalized] else { return nil }
            let updated = Entry(
                path: existing.path,
                name: existing.name,
                kind: existing.kind,
                modifiedAt: modifiedAt,
                size: existing.kind == .file ? max(0, size) : 0
            )
            entries[normalized] = updated
            return recordBatchLocked(changedPaths: [normalized])
        }
        if let dispatch {
            notify(dispatch.1, batch: dispatch.0)
        }
    }

    public func removePath(_ path: String, recursive: Bool = true) {
        let normalized = APFSCrawler.normalizePath(path)
        guard !normalized.isEmpty else { return }

        let prefixWithSlash = normalized == "/" ? "/" : normalized + "/"
        let dispatch = lock.withLock { () -> (FileSystemBatch, [InMemoryFileSystemWatcher])? in
            var removedPaths: [String] = []
            if entries.removeValue(forKey: normalized) != nil {
                removedPaths.append(normalized)
            }
            if recursive {
                let childPaths = entries.keys.filter { $0.hasPrefix(prefixWithSlash) }.sorted()
                for childPath in childPaths {
                    entries.removeValue(forKey: childPath)
                    removedPaths.append(childPath)
                }
            }
            guard !removedPaths.isEmpty else { return nil }
            return recordBatchLocked(changedPaths: removedPaths)
        }
        if let dispatch {
            notify(dispatch.1, batch: dispatch.0)
        }
    }

    public func renamePath(from oldPath: String, to newPath: String) {
        let oldNormalized = APFSCrawler.normalizePath(oldPath)
        let newNormalized = APFSCrawler.normalizePath(newPath)
        guard !oldNormalized.isEmpty, !newNormalized.isEmpty, oldNormalized != newNormalized else {
            return
        }

        let oldPrefixWithSlash = oldNormalized == "/" ? "/" : oldNormalized + "/"
        let dispatch = lock.withLock { () -> (FileSystemBatch, [InMemoryFileSystemWatcher])? in
            var moves: [(old: String, newEntry: Entry)] = []

            if let rootEntry = entries[oldNormalized] {
                let movedName = APFSCrawler.lastPathComponent(of: newNormalized)
                let movedEntry = Entry(
                    path: newNormalized,
                    name: movedName,
                    kind: rootEntry.kind,
                    modifiedAt: rootEntry.modifiedAt,
                    size: rootEntry.size
                )
                moves.append((old: oldNormalized, newEntry: movedEntry))
            }

            let descendantKeys = entries.keys.filter { $0.hasPrefix(oldPrefixWithSlash) }.sorted()
            for key in descendantKeys {
                guard let child = entries[key] else { continue }
                let suffix = key.dropFirst(oldNormalized.count)
                let destination = newNormalized == "/" ? String(suffix) : newNormalized + suffix
                let movedChild = Entry(
                    path: destination,
                    name: child.name,
                    kind: child.kind,
                    modifiedAt: child.modifiedAt,
                    size: child.size
                )
                moves.append((old: key, newEntry: movedChild))
            }

            guard !moves.isEmpty else { return nil }

            for move in moves {
                entries.removeValue(forKey: move.old)
            }
            for move in moves {
                insertEntryLocked(move.newEntry)
            }

            var changed: [String] = []
            changed.reserveCapacity(moves.count * 2)
            for move in moves {
                changed.append(move.old)
                changed.append(move.newEntry.path)
            }
            return recordBatchLocked(changedPaths: changed)
        }
        if let dispatch {
            notify(dispatch.1, batch: dispatch.0)
        }
    }

    public func triggerDirectoryRescan(at directoryPath: String) {
        let normalized = APFSCrawler.normalizePath(directoryPath)
        guard !normalized.isEmpty else { return }

        let dispatch = lock.withLock { () -> (FileSystemBatch, [InMemoryFileSystemWatcher]) in
            recordBatchLocked(rescanDirectoryPaths: [normalized])
        }
        notify(dispatch.1, batch: dispatch.0)
    }

    public func triggerFullRescan() {
        let dispatch = lock.withLock { () -> (FileSystemBatch, [InMemoryFileSystemWatcher]) in
            recordBatchLocked(requiresFullRescan: true)
        }
        notify(dispatch.1, batch: dispatch.0)
    }

    public func setInaccessibleRoots(_ roots: Set<String>) {
        lock.withLock {
            inaccessibleRoots = Set(
                roots
                    .map(APFSCrawler.normalizePath)
                    .filter { !$0.isEmpty }
            )
        }
    }

    // MARK: - Watcher Registration

    fileprivate func registerWatcher(
        _ watcher: InMemoryFileSystemWatcher,
        sinceEventID: UInt64?
    ) -> [FileSystemBatch] {
        lock.withLock {
            pruneDeadWatchersLocked()
            watchers[ObjectIdentifier(watcher)] = WeakWatcherBox(watcher)

            guard let sinceEventID else { return [] }
            return eventHistory
                .filter { $0.batch.latestEventID > sinceEventID }
                .map(\.batch)
        }
    }

    fileprivate func unregisterWatcher(_ watcher: InMemoryFileSystemWatcher) {
        lock.withLock {
            watchers.removeValue(forKey: ObjectIdentifier(watcher))
            pruneDeadWatchersLocked()
        }
    }

    // MARK: - Private Helpers

    private struct Snapshot: Sendable {
        let entries: [String: Entry]
        let childrenByParent: [String: [Entry]]
        let inaccessibleRoots: Set<String>
    }

    private func takeSnapshot() -> Snapshot {
        lock.withLock {
            var children: [String: [Entry]] = [:]
            children.reserveCapacity(entries.count)
            for entry in entries.values where entry.path != "/" {
                let parent = APFSCrawler.parentDirectory(of: entry.path)
                guard !parent.isEmpty else { continue }
                children[parent, default: []].append(entry)
            }
            for key in children.keys {
                children[key]?.sort { $0.name < $1.name }
            }
            return Snapshot(
                entries: entries,
                childrenByParent: children,
                inaccessibleRoots: inaccessibleRoots
            )
        }
    }

    private func drainQueue(
        queue: inout [(path: String, depth: Int)],
        maxDepth: Int,
        snapshot: Snapshot,
        items: inout [IndexedItem],
        seenItemPaths: inout Set<String>,
        visitedDirs: inout Set<String>,
        inaccessibleRoots: inout [String],
        inaccessibleRootSet: inout Set<String>,
        onProgress: (@Sendable (Int) -> Void)?,
        shouldCancel: (@Sendable () -> Bool)?
    ) {
        var queueIndex = 0
        while queueIndex < queue.count && items.count < config.maxIndexedItems {
            if shouldCancel?() == true {
                return
            }

            let current = queue[queueIndex]
            queueIndex += 1

            let dirPath = current.path
            let depth = current.depth

            if snapshot.inaccessibleRoots.contains(dirPath) {
                if inaccessibleRootSet.insert(dirPath).inserted {
                    inaccessibleRoots.append(dirPath)
                }
                continue
            }

            guard let children = snapshot.childrenByParent[dirPath] else { continue }
            for child in children {
                if shouldCancel?() == true || items.count >= config.maxIndexedItems {
                    return
                }
                guard !APFSCrawler.ignoredEntryNames.contains(child.name) else { continue }
                guard !APFSCrawler.isPathExcluded(child.path, prefixes: normalizedExcludedPrefixes) else {
                    continue
                }

                switch child.kind {
                case .file:
                    guard seenItemPaths.insert(child.path).inserted else { continue }
                    items.append(makeItem(for: child))
                    if items.count % Self.progressInterval == 0 {
                        onProgress?(items.count)
                    }

                case .application:
                    guard seenItemPaths.insert(child.path).inserted else { continue }
                    items.append(makeItem(for: child))
                    if items.count % Self.progressInterval == 0 {
                        onProgress?(items.count)
                    }

                case .folder:
                    guard !isSkippedDirectory(name: child.name, path: child.path) else { continue }

                    let ext = APFSCrawler.lowercaseExtension(of: child.name)
                    if ext == "app" {
                        guard seenItemPaths.insert(child.path).inserted else { continue }
                        let parentName = APFSCrawler.lastPathComponent(of: dirPath)
                        let appItem = APFSCrawler.makeApplicationItem(
                            path: child.path,
                            bundleName: child.name,
                            parentName: parentName,
                            modifiedAt: child.modifiedAt
                        )
                        items.append(appItem)
                        if items.count % Self.progressInterval == 0 {
                            onProgress?(items.count)
                        }
                        continue
                    }

                    if seenItemPaths.insert(child.path).inserted {
                        items.append(makeItem(for: child))
                        if items.count % Self.progressInterval == 0 {
                            onProgress?(items.count)
                        }
                    }

                    if snapshot.inaccessibleRoots.contains(child.path) {
                        if inaccessibleRootSet.insert(child.path).inserted {
                            inaccessibleRoots.append(child.path)
                        }
                        continue
                    }

                    if !APFSCrawler.opaqueBundleExtensions.contains(ext) && depth < maxDepth {
                        if visitedDirs.insert(child.path).inserted {
                            queue.append((path: child.path, depth: depth + 1))
                        }
                    }

                case .systemSetting, .calculator:
                    continue
                }
            }
        }
    }

    private func insertEntryLocked(_ entry: Entry) {
        ensureParentFoldersLocked(for: entry.path, modifiedAt: entry.modifiedAt)
        entries[entry.path] = entry
    }

    private func ensureParentFoldersLocked(for path: String, modifiedAt: Double) {
        var current = APFSCrawler.parentDirectory(of: path)
        while !current.isEmpty && current != "/" {
            if entries[current] != nil {
                break
            }
            entries[current] = Entry(
                path: current,
                kind: .folder,
                modifiedAt: modifiedAt,
                size: 0
            )
            current = APFSCrawler.parentDirectory(of: current)
        }
    }

    private func recordBatchLocked(
        changedPaths: [String] = [],
        rescanDirectoryPaths: [String] = [],
        requiresFullRescan: Bool = false
    ) -> (FileSystemBatch, [InMemoryFileSystemWatcher]) {
        eventID &+= 1
        let batch = FileSystemBatch(
            changedPaths: changedPaths,
            rescanDirectoryPaths: rescanDirectoryPaths,
            requiresFullRescan: requiresFullRescan,
            latestEventID: eventID
        )
        eventHistory.append(EventRecord(batch: batch))
        if eventHistory.count > Self.maxEventHistory {
            eventHistory.removeFirst(eventHistory.count - Self.maxEventHistory)
        }

        pruneDeadWatchersLocked()
        let activeWatchers = watchers.values.compactMap(\.watcher)
        return (batch, activeWatchers)
    }

    private func pruneDeadWatchersLocked() {
        watchers = watchers.filter { $0.value.watcher != nil }
    }

    private func notify(_ targetWatchers: [InMemoryFileSystemWatcher], batch: FileSystemBatch) {
        for watcher in targetWatchers {
            watcher.deliver(batch)
        }
    }

    private func isSkippedDirectory(name: String, path: String) -> Bool {
        if config.excludedDirectoryNames.contains(name) {
            return true
        }
        if config.skipHiddenDirectories
            && APFSCrawler.isHiddenDirectoryName(name)
            && !normalizedRootSet.contains(path)
        {
            return true
        }
        return false
    }

    private func makeItem(for entry: Entry) -> IndexedItem {
        switch entry.kind {
        case .application:
            let parentName = APFSCrawler.lastPathComponent(
                of: APFSCrawler.parentDirectory(of: entry.path)
            )
            return APFSCrawler.makeApplicationItem(
                path: entry.path,
                bundleName: entry.name,
                parentName: parentName,
                modifiedAt: entry.modifiedAt
            )
        case .folder:
            return IndexedItem(
                path: entry.path,
                name: entry.name,
                kind: .folder,
                modifiedAt: entry.modifiedAt,
                size: 0
            )
        case .file:
            return IndexedItem(
                path: entry.path,
                name: entry.name,
                kind: .file,
                modifiedAt: entry.modifiedAt,
                size: entry.size
            )
        case .systemSetting, .calculator:
            return IndexedItem(
                path: entry.path,
                name: entry.name,
                kind: entry.kind,
                modifiedAt: entry.modifiedAt,
                size: entry.size
            )
        }
    }
}

/// Watcher created by ``InMemoryFileSystem`` that receives deterministic batches synchronously.
public final class InMemoryFileSystemWatcher: FileSystemWatcher, @unchecked Sendable {
    private weak var fileSystem: InMemoryFileSystem?
    private let roots: [String]
    private let sinceEventID: UInt64?
    private let onBatch: @Sendable (FileSystemBatch) -> Void

    private let lock = NSLock()
    private var isRunning = false

    init(
        fileSystem: InMemoryFileSystem,
        roots: [String],
        sinceEventID: UInt64?,
        onBatch: @escaping @Sendable (FileSystemBatch) -> Void
    ) {
        self.fileSystem = fileSystem
        self.roots = Array(
            Set(
                roots
                    .map(APFSCrawler.normalizePath)
                    .filter { !$0.isEmpty }
            )
        )
        self.sinceEventID = sinceEventID
        self.onBatch = onBatch
    }

    deinit {
        stop()
    }

    @discardableResult
    public func start() -> Bool {
        guard !roots.isEmpty, let fileSystem else {
            return false
        }

        let shouldRegister = lock.withLock { () -> Bool in
            if isRunning {
                return false
            }
            isRunning = true
            return true
        }
        guard shouldRegister else {
            return true
        }

        let replayBatches = fileSystem.registerWatcher(self, sinceEventID: sinceEventID)
        for batch in replayBatches {
            deliver(batch)
        }
        return true
    }

    public func stop() {
        let wasRunning = lock.withLock { () -> Bool in
            let current = isRunning
            isRunning = false
            return current
        }
        if wasRunning {
            fileSystem?.unregisterWatcher(self)
        }
    }

    fileprivate func deliver(_ batch: FileSystemBatch) {
        guard lock.withLock({ isRunning }) else { return }

        if batch.requiresFullRescan {
            onBatch(batch)
            return
        }

        let filteredChanged = batch.changedPaths.filter(isWithinRoots)
        let filteredRescan = batch.rescanDirectoryPaths.filter(isWithinRoots)
        guard !filteredChanged.isEmpty || !filteredRescan.isEmpty else {
            return
        }

        onBatch(
            FileSystemBatch(
                changedPaths: filteredChanged,
                rescanDirectoryPaths: filteredRescan,
                requiresFullRescan: false,
                latestEventID: batch.latestEventID
            )
        )
    }

    private func isWithinRoots(_ path: String) -> Bool {
        let normalized = APFSCrawler.normalizePath(path)
        guard !normalized.isEmpty else { return false }
        for root in roots {
            if root == "/" || normalized == root || normalized.hasPrefix(root + "/") {
                return true
            }
        }
        return false
    }
}

/// Pre-built anonymous synthetic macOS drive fixtures for repeatable CI tests.
public enum SyntheticDriveFixture {
    public static func anonymousMacDrive(
        homePath: String = "/Users/demo",
        databasePath: String = ":memory:",
        maxIndexedItems: Int = 50_000,
        enableVectorSearch: Bool = true
    ) -> (config: SearchConfig, fileSystem: InMemoryFileSystem) {
        let normalizedHome = APFSCrawler.normalizePath(homePath)
        let config = SearchConfig(
            roots: [
                "/Applications",
                "/System/Applications",
                normalizedHome,
            ],
            excludedDirectoryNames: SearchConfig.default().excludedDirectoryNames,
            excludedPathPrefixes: ["\(normalizedHome)/Library"],
            databasePath: databasePath,
            maxDepth: 10,
            maxIndexedItems: maxIndexedItems,
            enableVectorSearch: enableVectorSearch
        )

        let fileSystem = InMemoryFileSystem(config: config)

        let applications = [
            "/Applications/Safari.app",
            "/Applications/Terminal.app",
            "/Applications/Firefox.app",
            "/Applications/Notes.app",
            "/System/Applications/Calendar.app",
            "/System/Applications/Calculator.app",
            "/System/Applications/Preview.app",
            "/System/Applications/System Settings.app",
        ]
        for appPath in applications {
            fileSystem.addApplication(at: appPath)
        }
        // Include a file inside an .app bundle to verify bundle opacity.
        fileSystem.addFile(at: "/Applications/Safari.app/Contents/Info.plist", size: 2_048)

        let files: [(relativePath: String, size: Int64)] = [
            ("Documents/Finance/Q4_Budget_2025.xlsx", 48_128),
            ("Documents/Finance/Monthly_Expenses_2025.csv", 12_288),
            ("Documents/Taxes/Tax_Return_2025.pdf", 256_000),
            ("Documents/Billing/Client_Invoice_Oct.pdf", 84_512),
            ("Documents/Travel/Flight_Receipt_SFO.pdf", 64_000),
            ("Documents/Legal/Office_Lease_Renewal.pdf", 512_000),
            ("Projects/scout/Architecture_Notes.md", 16_384),
            ("Projects/scout/Package.swift", 2_048),
            ("Projects/scout/README.md", 4_096),
            ("Projects/scout/.git/config", 512),
            ("Projects/scout/node_modules/pkg/index.js", 1_024),
            ("Projects/scout/target/debug/bin", 131_072),
            ("Projects/scout/docs/target", 1_536),
            ("Downloads/Design_Spec_v2.pdf", 320_000),
            ("Notes/Quarterly_Roadmap.md", 8_192),
        ]
        for file in files {
            fileSystem.addFile(
                at: "\(normalizedHome)/\(file.relativePath)",
                size: file.size
            )
        }

        return (config: config, fileSystem: fileSystem)
    }
}
