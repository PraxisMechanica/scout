import Foundation

/// Summary returned by a full crawl of configured filesystem roots.
public struct CrawlResult: Sendable {
    public let items: [IndexedItem]
    public let inaccessibleRoots: [String]
    public let elapsedMilliseconds: Double

    public init(
        items: [IndexedItem],
        inaccessibleRoots: [String],
        elapsedMilliseconds: Double
    ) {
        self.items = items
        self.inaccessibleRoots = inaccessibleRoots
        self.elapsedMilliseconds = elapsedMilliseconds
    }
}

/// A coalesced batch of filesystem events emitted by a ``FileSystemWatcher``.
public struct FileSystemBatch: Sendable {
    /// Deduplicated paths that were created, modified, renamed, removed, or whose root changed.
    /// Callers inspect filesystem existence (for example, via `statItem(at:)`) to decide upsert vs delete.
    public let changedPaths: [String]

    /// Deduplicated directory or root paths where subtree rescans, root changes,
    /// mount/unmount, or drop flags fired.
    public let rescanDirectoryPaths: [String]

    /// `true` when kernel/user event queues overflowed, event IDs wrapped, or a subtree rescan
    /// had no concrete path to target.
    public let requiresFullRescan: Bool

    /// Highest observed event ID at the time the batch was flushed.
    public let latestEventID: UInt64

    public init(
        changedPaths: [String],
        rescanDirectoryPaths: [String],
        requiresFullRescan: Bool,
        latestEventID: UInt64
    ) {
        self.changedPaths = changedPaths
        self.rescanDirectoryPaths = rescanDirectoryPaths
        self.requiresFullRescan = requiresFullRescan
        self.latestEventID = latestEventID
    }
}

/// Port for crawling and inspecting filesystem items.
public protocol FileSystemCrawler: Sendable {
    func crawl(
        onProgress: (@Sendable (Int) -> Void)?,
        shouldCancel: (@Sendable () -> Bool)?
    ) -> CrawlResult

    func crawlDirectory(
        at path: String,
        maxDepth: Int?,
        shouldCancel: (@Sendable () -> Bool)?
    ) -> [IndexedItem]

    func statItem(at path: String) -> IndexedItem?
}

public extension FileSystemCrawler {
    func crawl() -> CrawlResult {
        crawl(onProgress: nil, shouldCancel: nil)
    }

    func crawl(onProgress: (@Sendable (Int) -> Void)?) -> CrawlResult {
        crawl(onProgress: onProgress, shouldCancel: nil)
    }

    func crawl(shouldCancel: (@Sendable () -> Bool)?) -> CrawlResult {
        crawl(onProgress: nil, shouldCancel: shouldCancel)
    }

    func crawlDirectory(at path: String) -> [IndexedItem] {
        crawlDirectory(at: path, maxDepth: nil, shouldCancel: nil)
    }

    func crawlDirectory(at path: String, maxDepth: Int?) -> [IndexedItem] {
        crawlDirectory(at: path, maxDepth: maxDepth, shouldCancel: nil)
    }

    func crawlDirectory(at path: String, shouldCancel: (@Sendable () -> Bool)?) -> [IndexedItem] {
        crawlDirectory(at: path, maxDepth: nil, shouldCancel: shouldCancel)
    }
}

/// Port for an incremental filesystem event watcher.
public protocol FileSystemWatcher: AnyObject, Sendable {
    @discardableResult
    func start() -> Bool
    func stop()
}

/// Factory port for reading the current event watermark and creating watchers.
public protocol FileSystemWatcherFactory: Sendable {
    func currentEventID() -> UInt64

    func makeWatcher(
        roots: [String],
        sinceEventID: UInt64?,
        latency: TimeInterval,
        onBatch: @escaping @Sendable (FileSystemBatch) -> Void
    ) -> any FileSystemWatcher
}
