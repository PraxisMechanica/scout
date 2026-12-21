import CoreServices
import Dispatch
import Foundation

/// A coalesced batch of filesystem events emitted by ``FSEventsWatcher``.
public struct FileSystemBatch: Sendable {
    /// Deduplicated paths that were created, modified, renamed, removed, or whose root changed.
    /// Callers inspect filesystem existence (for example, via `lstat`) to decide upsert vs delete.
    public let changedPaths: [String]

    /// Deduplicated directory or root paths where `kFSEventStreamEventFlagMustScanSubDirs`,
    /// `kFSEventStreamEventFlagRootChanged`, mount/unmount, or drop flags fired.
    public let rescanDirectoryPaths: [String]

    /// `true` when kernel/user event queues overflowed, event IDs wrapped, or a subtree rescan
    /// had no concrete path to target.
    public let requiresFullRescan: Bool

    /// Highest observed FSEvents event ID at the time the batch was flushed.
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

/// Incremental macOS `FSEvents` filesystem watcher with burst coalescing and safe teardown.
public final class FSEventsWatcher: @unchecked Sendable {
    /// Small reference box held by `FSEventStreamContext.info`.
    ///
    /// It holds only a `weak` reference to ``FSEventsWatcher`` so `FSEventStreamRef` and
    /// `FSEventsWatcher` can never form a retain cycle, and `detach()` ensures any callback
    /// delivered concurrently with teardown immediately becomes a no-op.
    private final class CallbackContext: @unchecked Sendable {
        private let lock = NSLock()
        private weak var watcher: FSEventsWatcher?

        init(watcher: FSEventsWatcher) {
            self.watcher = watcher
        }

        func handleEvents(
            numEvents: Int,
            eventPaths: UnsafeMutableRawPointer,
            eventFlags: UnsafePointer<FSEventStreamEventFlags>,
            eventIds: UnsafePointer<FSEventStreamEventId>
        ) {
            let target = lock.withLock { watcher }
            target?.receiveEvents(
                numEvents: numEvents,
                eventPaths: eventPaths,
                eventFlags: eventFlags,
                eventIds: eventIds
            )
        }

        func detach() {
            lock.withLock {
                watcher = nil
            }
        }
    }

    private struct TeardownResources: @unchecked Sendable {
        let stream: FSEventStreamRef?
        let contextBox: CallbackContext?
        let pendingWorkItem: DispatchWorkItem?
    }

    private static let itemMutationFlags: FSEventStreamEventFlags = FSEventStreamEventFlags(
        kFSEventStreamEventFlagItemCreated
            | kFSEventStreamEventFlagItemRemoved
            | kFSEventStreamEventFlagItemInodeMetaMod
            | kFSEventStreamEventFlagItemRenamed
            | kFSEventStreamEventFlagItemModified
            | kFSEventStreamEventFlagItemFinderInfoMod
            | kFSEventStreamEventFlagItemChangeOwner
            | kFSEventStreamEventFlagItemXattrMod
            | kFSEventStreamEventFlagItemCloned
    )

    private static let overflowFlags: FSEventStreamEventFlags = FSEventStreamEventFlags(
        kFSEventStreamEventFlagKernelDropped
            | kFSEventStreamEventFlagUserDropped
            | kFSEventStreamEventFlagEventIdsWrapped
    )

    private static let rescanFlags: FSEventStreamEventFlags = FSEventStreamEventFlags(
        kFSEventStreamEventFlagMustScanSubDirs
            | kFSEventStreamEventFlagRootChanged
            | kFSEventStreamEventFlagMount
            | kFSEventStreamEventFlagUnmount
    )

    private let roots: [String]
    private let initialEventID: UInt64?
    private let latency: TimeInterval
    private let maxBatchDelay: TimeInterval
    private let onBatch: @Sendable (FileSystemBatch) -> Void

    private let eventQueue: DispatchQueue
    private let queueKey = DispatchSpecificKey<Void>()
    private let lock = NSLock()

    // State guarded by `lock`.
    private var stream: FSEventStreamRef?
    private var contextBox: CallbackContext?
    private var isRunning = false
    private var hasStartedOnce = false
    private var latestEventID: UInt64
    private var pendingChangedPaths: [String] = []
    private var pendingChangedPathSet: Set<String> = []
    private var pendingRescanPaths: [String] = []
    private var pendingRescanPathSet: Set<String> = []
    private var pendingRequiresFullRescan = false
    private var pendingWorkItem: DispatchWorkItem?
    private var firstPendingUptimeNanos: UInt64?

    /// Returns the system's current FSEvents event ID watermark.
    public static func currentSystemEventID() -> UInt64 {
        FSEventsGetCurrentEventId()
    }

    /// Creates a new watcher for the given root paths.
    ///
    /// Empty and nonexistent roots are filtered out when ``start()`` is called.
    public init(
        roots: [String],
        sinceEventID: UInt64? = nil,
        latency: TimeInterval = 0.35,
        onBatch: @escaping @Sendable (FileSystemBatch) -> Void
    ) {
        self.roots = roots
        self.initialEventID = sinceEventID
        let clampedLatency = latency.isFinite ? max(0.0, latency) : 0.35
        self.latency = clampedLatency
        self.maxBatchDelay = clampedLatency > 0 ? max(clampedLatency * 4.0, 1.0) : 0.0
        self.onBatch = onBatch
        self.latestEventID = sinceEventID ?? Self.currentSystemEventID()

        let queue = DispatchQueue(
            label: "com.scout.fsevents-watcher",
            qos: .utility
        )
        queue.setSpecific(key: queueKey, value: ())
        self.eventQueue = queue
    }

    deinit {
        stop()
    }

    /// Starts watching the configured valid roots.
    ///
    /// Idempotent and thread-safe: returns `true` if the stream is already running or was started,
    /// and `false` if no valid roots exist or stream creation/start failed.
    @discardableResult
    public func start() -> Bool {
        lock.lock()
        if isRunning, stream != nil {
            lock.unlock()
            return true
        }
        let useSinceNow: Bool
        let startEventID: UInt64
        if let initialEventID {
            useSinceNow = false
            startEventID = max(latestEventID, initialEventID)
        } else if hasStartedOnce && latestEventID > 0 {
            useSinceNow = false
            startEventID = latestEventID
        } else {
            useSinceNow = true
            startEventID = latestEventID
        }
        lock.unlock()

        let validRoots = Self.filterValidRoots(roots)
        guard !validRoots.isEmpty else {
            return false
        }

        let box = CallbackContext(watcher: self)
        let retainedInfo = Unmanaged.passRetained(box)
        defer {
            // Balances `passRetained` above. If `FSEventStreamCreate` retained the pointer via
            // `context.retain`, the stream owns its own retain until `FSEventStreamRelease`.
            // If it failed without retaining, `box` is released immediately.
            retainedInfo.release()
        }

        var context = FSEventStreamContext(
            version: 0,
            info: retainedInfo.toOpaque(),
            retain: { pointer in
                guard let pointer else { return nil }
                let retained = Unmanaged<CallbackContext>.fromOpaque(pointer).retain()
                return UnsafeRawPointer(retained.toOpaque())
            },
            release: { pointer in
                guard let pointer else { return }
                Unmanaged<CallbackContext>.fromOpaque(pointer).release()
            },
            copyDescription: nil
        )

        let callback: FSEventStreamCallback = {
            _,
            clientCallBackInfo,
            numEvents,
            eventPaths,
            eventFlags,
            eventIds in
            guard let clientCallBackInfo, numEvents > 0 else { return }
            let contextBox = Unmanaged<CallbackContext>
                .fromOpaque(clientCallBackInfo)
                .takeUnretainedValue()
            contextBox.handleEvents(
                numEvents: numEvents,
                eventPaths: eventPaths,
                eventFlags: eventFlags,
                eventIds: eventIds
            )
        }

        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagUseCFTypes
                | kFSEventStreamCreateFlagNoDefer
        )
        let sinceWhen: FSEventStreamEventId = useSinceNow
            ? FSEventStreamEventId(kFSEventStreamEventIdSinceNow)
            : FSEventStreamEventId(startEventID)

        guard let createdStream = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            validRoots as CFArray,
            sinceWhen,
            CFTimeInterval(latency),
            flags
        ) else {
            box.detach()
            return false
        }

        FSEventStreamSetDispatchQueue(createdStream, eventQueue)

        // Install state BEFORE calling FSEventStreamStart so replayed historical events
        // delivered from `sinceEventID` are never dropped by `guard isRunning else { return nil }`.
        let shouldStart = lock.withLock { () -> Bool in
            if isRunning, stream != nil {
                return false
            }
            self.stream = createdStream
            self.contextBox = box
            self.isRunning = true
            self.hasStartedOnce = true
            return true
        }

        if !shouldStart {
            // Another thread installed a stream concurrently; tear down our duplicate cleanly.
            box.detach()
            if DispatchQueue.getSpecific(key: queueKey) != nil {
                FSEventStreamInvalidate(createdStream)
                FSEventStreamRelease(createdStream)
            } else {
                let duplicate = TeardownResources(
                    stream: createdStream,
                    contextBox: nil,
                    pendingWorkItem: nil
                )
                eventQueue.sync {
                    if let streamRef = duplicate.stream {
                        FSEventStreamInvalidate(streamRef)
                        FSEventStreamRelease(streamRef)
                    }
                }
            }
            return true
        }

        // Serialize FSEventStreamStart on `eventQueue` with `stop()` teardown so a concurrent
        // `stop()` cannot invalidate/release `createdStream` while `FSEventStreamStart` runs.
        let pendingStream = TeardownResources(
            stream: createdStream,
            contextBox: box,
            pendingWorkItem: nil
        )
        let startStreamBlock: () -> Bool = { [weak self] in
            guard let self, let streamRef = pendingStream.stream else { return false }
            let stillInstalled = self.lock.withLock { self.stream == streamRef }
            guard stillInstalled else { return false }

            if FSEventStreamStart(streamRef) {
                return true
            }

            let rolledBack = self.lock.withLock { () -> Bool in
                guard self.stream == streamRef else { return false }
                self.stream = nil
                self.contextBox = nil
                self.isRunning = false
                return true
            }
            pendingStream.contextBox?.detach()
            if rolledBack {
                FSEventStreamInvalidate(streamRef)
                FSEventStreamRelease(streamRef)
            }
            return false
        }

        if DispatchQueue.getSpecific(key: queueKey) != nil {
            return startStreamBlock()
        } else {
            return eventQueue.sync(execute: startStreamBlock)
        }
    }

    /// Stops watching, invalidates, and releases the underlying `FSEventStreamRef`.
    ///
    /// Safe to call multiple times, from any thread, or from inside the `onBatch` callback.
    public func stop() {
        let resources = lock.withLock { () -> TeardownResources in
            let currentStream = stream
            let currentBox = contextBox
            let workItem = pendingWorkItem

            stream = nil
            contextBox = nil
            isRunning = false
            pendingWorkItem = nil
            firstPendingUptimeNanos = nil
            pendingChangedPaths.removeAll()
            pendingChangedPathSet.removeAll()
            pendingRescanPaths.removeAll()
            pendingRescanPathSet.removeAll()
            pendingRequiresFullRescan = false

            return TeardownResources(
                stream: currentStream,
                contextBox: currentBox,
                pendingWorkItem: workItem
            )
        }

        resources.pendingWorkItem?.cancel()
        resources.contextBox?.detach()

        guard resources.stream != nil else {
            return
        }

        if DispatchQueue.getSpecific(key: queueKey) != nil {
            if let streamRef = resources.stream {
                FSEventStreamStop(streamRef)
                FSEventStreamInvalidate(streamRef)
                FSEventStreamRelease(streamRef)
            }
        } else {
            eventQueue.sync {
                if let streamRef = resources.stream {
                    FSEventStreamStop(streamRef)
                    FSEventStreamInvalidate(streamRef)
                    FSEventStreamRelease(streamRef)
                }
            }
        }
    }

    private func receiveEvents(
        numEvents: Int,
        eventPaths: UnsafeMutableRawPointer,
        eventFlags: UnsafePointer<FSEventStreamEventFlags>,
        eventIds: UnsafePointer<FSEventStreamEventId>
    ) {
        let cfObject = Unmanaged<CFTypeRef>.fromOpaque(eventPaths).takeUnretainedValue()
        guard CFGetTypeID(cfObject) == CFArrayGetTypeID() else {
            return
        }

        let cfArray = unsafeDowncast(cfObject, to: CFArray.self)
        let count = min(numEvents, CFArrayGetCount(cfArray))
        guard count > 0 else { return }

        let sinceNowSentinel = FSEventStreamEventId(kFSEventStreamEventIdSinceNow)
        let historyDoneFlag = FSEventStreamEventFlags(kFSEventStreamEventFlagHistoryDone)
        let rootChangedFlag = FSEventStreamEventFlags(kFSEventStreamEventFlagRootChanged)
        let mustScanSubdirsFlag = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs)

        var newChangedPaths: [String] = []
        var newRescanPaths: [String] = []
        var sawFullRescan = false
        var maxEventID: UInt64 = 0

        for index in 0..<count {
            let flags = eventFlags[index]
            let eventID = eventIds[index]

            if eventID != sinceNowSentinel, eventID > maxEventID {
                maxEventID = eventID
            }

            if (flags & historyDoneFlag) != 0 {
                continue
            }

            let path: String
            if let rawElement = CFArrayGetValueAtIndex(cfArray, index) {
                let element = Unmanaged<CFTypeRef>.fromOpaque(rawElement).takeUnretainedValue()
                if CFGetTypeID(element) == CFStringGetTypeID() {
                    let cfString = unsafeDowncast(element, to: CFString.self)
                    path = cfString as String
                } else {
                    path = ""
                }
            } else {
                path = ""
            }

            let hasOverflow = (flags & Self.overflowFlags) != 0
            let hasRescan = (flags & Self.rescanFlags) != 0
            let hasRootChanged = (flags & rootChangedFlag) != 0
            let hasMustScanSubdirs = (flags & mustScanSubdirsFlag) != 0
            let hasItemMutation = (flags & Self.itemMutationFlags) != 0

            if hasOverflow {
                sawFullRescan = true
                if !path.isEmpty {
                    newRescanPaths.append(path)
                }
            }

            if hasRescan {
                if !path.isEmpty {
                    newRescanPaths.append(path)
                } else if hasMustScanSubdirs {
                    sawFullRescan = true
                }
            }

            if hasItemMutation || hasRootChanged {
                if !path.isEmpty {
                    newChangedPaths.append(path)
                }
            }
        }

        let immediateBatch: FileSystemBatch? = lock.withLock {
            guard isRunning else { return nil }

            if maxEventID > latestEventID {
                latestEventID = maxEventID
            }

            for path in newChangedPaths where pendingChangedPathSet.insert(path).inserted {
                pendingChangedPaths.append(path)
            }
            for path in newRescanPaths where pendingRescanPathSet.insert(path).inserted {
                pendingRescanPaths.append(path)
            }
            if sawFullRescan {
                pendingRequiresFullRescan = true
            }

            let hasPending = pendingRequiresFullRescan
                || !pendingChangedPaths.isEmpty
                || !pendingRescanPaths.isEmpty
            guard hasPending else { return nil }

            let nowNanos = DispatchTime.now().uptimeNanoseconds
            let firstNanos = firstPendingUptimeNanos ?? nowNanos
            firstPendingUptimeNanos = firstNanos

            let maxDelayNanos = UInt64(maxBatchDelay * 1_000_000_000.0)
            if latency == 0 || (nowNanos - firstNanos) >= maxDelayNanos {
                return drainPendingBatchLocked()
            }

            pendingWorkItem?.cancel()
            let remainingNanos = maxDelayNanos - (nowNanos - firstNanos)
            let debounceNanos = min(UInt64(latency * 1_000_000_000.0), remainingNanos)

            let workItem = DispatchWorkItem { [weak self] in
                self?.flushPendingBatch()
            }
            pendingWorkItem = workItem
            eventQueue.asyncAfter(
                deadline: .now() + .nanoseconds(Int(min(debounceNanos, UInt64(Int.max)))),
                execute: workItem
            )
            return nil
        }

        if let immediateBatch {
            onBatch(immediateBatch)
        }
    }

    private func flushPendingBatch() {
        let batch = lock.withLock { () -> FileSystemBatch? in
            guard isRunning else { return nil }
            return drainPendingBatchLocked()
        }

        if let batch {
            onBatch(batch)
        }
    }

    private func drainPendingBatchLocked() -> FileSystemBatch? {
        pendingWorkItem?.cancel()
        pendingWorkItem = nil
        firstPendingUptimeNanos = nil

        let hasPending = pendingRequiresFullRescan
            || !pendingChangedPaths.isEmpty
            || !pendingRescanPaths.isEmpty
        guard hasPending else { return nil }

        let batch = FileSystemBatch(
            changedPaths: pendingChangedPaths,
            rescanDirectoryPaths: pendingRescanPaths,
            requiresFullRescan: pendingRequiresFullRescan,
            latestEventID: latestEventID
        )

        pendingChangedPaths.removeAll(keepingCapacity: true)
        pendingChangedPathSet.removeAll(keepingCapacity: true)
        pendingRescanPaths.removeAll(keepingCapacity: true)
        pendingRescanPathSet.removeAll(keepingCapacity: true)
        pendingRequiresFullRescan = false

        return batch
    }

    private static func filterValidRoots(_ rawRoots: [String]) -> [String] {
        let fileManager = FileManager.default
        var seen: Set<String> = []
        var result: [String] = []
        result.reserveCapacity(rawRoots.count)

        for root in rawRoots {
            guard !root.isEmpty else { continue }
            guard fileManager.fileExists(atPath: root) else { continue }
            if seen.insert(root).inserted {
                result.append(root)
            }
        }
        return result
    }
}
