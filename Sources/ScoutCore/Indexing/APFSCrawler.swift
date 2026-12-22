import Darwin
import Foundation

public struct APFSCrawler: FileSystemCrawler {
    public typealias CrawlResult = ScoutCore.CrawlResult

    private static let bulkBufferSize = 65_536
    private static let progressInterval = 2_000
    static let ignoredEntryNames: Set<String> = [".", "..", ".DS_Store"]
    static let opaqueBundleExtensions: Set<String> = [
        "app",
        "framework",
        "xcarchive",
        "photoslibrary",
        "appex",
        "kext",
        "bundle",
        "xcodeproj",
        "xcworkspace",
        "playground",
    ]

    private let config: SearchConfig
    private let normalizedRootSet: Set<String>

    public init(config: SearchConfig) {
        self.config = config
        self.normalizedRootSet = Set(
            config.roots
                .map(Self.normalizePath)
                .filter { !$0.isEmpty }
        )
    }

    public func crawl(
        onProgress: (@Sendable (Int) -> Void)? = nil,
        shouldCancel: (@Sendable () -> Bool)? = nil
    ) -> CrawlResult {
        let startNanos = DispatchTime.now().uptimeNanoseconds

        guard config.maxIndexedItems > 0, shouldCancel?() != true else {
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - startNanos) / 1_000_000.0
            return CrawlResult(items: [], inaccessibleRoots: [], elapsedMilliseconds: elapsed)
        }

        let homePath = Self.normalizePath(FileManager.default.homeDirectoryForCurrentUser.path)
        let normalizedPrefixes = Self.normalizeExcludedPrefixes(config.excludedPathPrefixes)

        let bulkBuffer = UnsafeMutableRawBufferPointer.allocate(
            byteCount: Self.bulkBufferSize,
            alignment: 8
        )
        defer { bulkBuffer.deallocate() }

        var items: [IndexedItem] = []
        items.reserveCapacity(min(config.maxIndexedItems, 16_384))
        var seenItemPaths: Set<String> = []
        seenItemPaths.reserveCapacity(min(config.maxIndexedItems, 16_384))
        var visitedCanonicalDirs: Set<String> = []
        var inaccessibleRoots: [String] = []
        var inaccessibleRootSet: Set<String> = []
        var queue: [(path: String, canonicalPath: String, depth: Int)] = []
        queue.reserveCapacity(1_024)

        for rawRoot in config.roots {
            if shouldCancel?() == true {
                break
            }
            let normalizedRoot = Self.normalizePath(rawRoot)
            guard !normalizedRoot.isEmpty else { continue }
            guard !Self.isPathExcluded(normalizedRoot, prefixes: normalizedPrefixes) else { continue }

            let rootExt = Self.lowercaseExtension(of: Self.lastPathComponent(of: normalizedRoot))
            if rootExt == "app" {
                if let appItem = Self.statApplicationBundle(at: normalizedRoot) {
                    if seenItemPaths.insert(appItem.path).inserted {
                        items.append(appItem)
                        if items.count % Self.progressInterval == 0 {
                            onProgress?(items.count)
                        }
                        if items.count >= config.maxIndexedItems {
                            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - startNanos) / 1_000_000.0
                            return CrawlResult(
                                items: items,
                                inaccessibleRoots: inaccessibleRoots,
                                elapsedMilliseconds: elapsed
                            )
                        }
                    }
                }
                continue
            }

            let canonicalRoot = Self.canonicalPath(for: normalizedRoot) ?? normalizedRoot
            if visitedCanonicalDirs.insert(canonicalRoot).inserted {
                queue.append((path: normalizedRoot, canonicalPath: canonicalRoot, depth: 0))
            }
        }

        drainQueue(
            queue: &queue,
            maxDepth: max(0, config.maxDepth),
            homePath: homePath,
            normalizedPrefixes: normalizedPrefixes,
            bulkBuffer: bulkBuffer,
            items: &items,
            seenItemPaths: &seenItemPaths,
            visitedCanonicalDirs: &visitedCanonicalDirs,
            inaccessibleRoots: &inaccessibleRoots,
            inaccessibleRootSet: &inaccessibleRootSet,
            onProgress: onProgress,
            shouldCancel: shouldCancel
        )

        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - startNanos) / 1_000_000.0
        return CrawlResult(
            items: items,
            inaccessibleRoots: inaccessibleRoots,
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

        let normalizedRoot = Self.normalizePath(path)
        guard !normalizedRoot.isEmpty else { return [] }

        let homePath = Self.normalizePath(FileManager.default.homeDirectoryForCurrentUser.path)
        let normalizedPrefixes = Self.normalizeExcludedPrefixes(config.excludedPathPrefixes)
        guard !Self.isPathExcluded(normalizedRoot, prefixes: normalizedPrefixes) else { return [] }

        let rootExt = Self.lowercaseExtension(of: Self.lastPathComponent(of: normalizedRoot))
        if rootExt == "app" {
            if let appItem = Self.statApplicationBundle(at: normalizedRoot) {
                return [appItem]
            }
            return []
        }

        let bulkBuffer = UnsafeMutableRawBufferPointer.allocate(
            byteCount: Self.bulkBufferSize,
            alignment: 8
        )
        defer { bulkBuffer.deallocate() }

        var items: [IndexedItem] = []
        var seenItemPaths: Set<String> = []
        var visitedCanonicalDirs: Set<String> = []
        var inaccessibleRoots: [String] = []
        var inaccessibleRootSet: Set<String> = []

        let canonicalRoot = Self.canonicalPath(for: normalizedRoot) ?? normalizedRoot
        visitedCanonicalDirs.insert(canonicalRoot)

        var queue: [(path: String, canonicalPath: String, depth: Int)] = [
            (path: normalizedRoot, canonicalPath: canonicalRoot, depth: 0)
        ]
        drainQueue(
            queue: &queue,
            maxDepth: resolvedMaxDepth,
            homePath: homePath,
            normalizedPrefixes: normalizedPrefixes,
            bulkBuffer: bulkBuffer,
            items: &items,
            seenItemPaths: &seenItemPaths,
            visitedCanonicalDirs: &visitedCanonicalDirs,
            inaccessibleRoots: &inaccessibleRoots,
            inaccessibleRootSet: &inaccessibleRootSet,
            onProgress: nil,
            shouldCancel: shouldCancel
        )

        return items
    }

    public func statItem(at path: String) -> IndexedItem? {
        let normalized = Self.normalizePath(path)
        guard !normalized.isEmpty else { return nil }

        let name = Self.lastPathComponent(of: normalized)
        guard !name.isEmpty, !Self.ignoredEntryNames.contains(name) else {
            return nil
        }

        let normalizedPrefixes = Self.normalizeExcludedPrefixes(config.excludedPathPrefixes)
        guard !Self.isPathExcluded(normalized, prefixes: normalizedPrefixes) else {
            return nil
        }

        var st = stat()
        guard lstat(normalized, &st) == 0 else {
            return nil
        }

        let fileType = st.st_mode & S_IFMT
        let ext = Self.lowercaseExtension(of: name)

        switch fileType {
        case S_IFREG:
            return IndexedItem(
                path: normalized,
                name: name,
                kind: .file,
                modifiedAt: Self.unixTimestamp(from: st.st_mtimespec),
                size: Int64(max(0, st.st_size))
            )
        case S_IFDIR:
            guard !isSkippedDirectory(name: name, path: normalized) else {
                return nil
            }
            if ext == "app" {
                let parentName = Self.lastPathComponent(of: Self.parentDirectory(of: normalized))
                return Self.makeApplicationItem(
                    path: normalized,
                    bundleName: name,
                    parentName: parentName,
                    modifiedAt: Self.unixTimestamp(from: st.st_mtimespec)
                )
            }
            return IndexedItem(
                path: normalized,
                name: name,
                kind: .folder,
                modifiedAt: Self.unixTimestamp(from: st.st_mtimespec),
                size: 0
            )
        case S_IFLNK:
            guard ext == "app" else { return nil }
            return Self.statApplicationBundle(at: normalized)
        default:
            return nil
        }
    }

    private func drainQueue(
        queue: inout [(path: String, canonicalPath: String, depth: Int)],
        maxDepth: Int,
        homePath: String,
        normalizedPrefixes: [(exact: String, withSlash: String)],
        bulkBuffer: UnsafeMutableRawBufferPointer,
        items: inout [IndexedItem],
        seenItemPaths: inout Set<String>,
        visitedCanonicalDirs: inout Set<String>,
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

            if queueIndex >= 1_024 && queueIndex * 2 >= queue.count {
                queue.removeFirst(queueIndex)
                queueIndex = 0
            }

            let dirPath = current.path
            let dirCanonicalPath = current.canonicalPath
            let depth = current.depth
            let parentName = Self.lastPathComponent(of: dirPath)

            // Allow symlinked top-level roots (e.g. /var -> /private/var),
            // but never follow symlinks for discovered subdirectories.
            var openFlags: Int32 = O_RDONLY | O_DIRECTORY | O_NONBLOCK | O_CLOEXEC
            if depth > 0 {
                openFlags |= O_NOFOLLOW
            }

            let dirfd = open(dirPath, openFlags)
            if dirfd < 0 {
                let err = errno
                if (err == EPERM || err == EACCES)
                    && Self.shouldRecordInaccessible(path: dirPath, depth: depth, homePath: homePath)
                    && inaccessibleRootSet.insert(dirPath).inserted
                {
                    inaccessibleRoots.append(dirPath)
                }
                continue
            }

            var closed = false
            defer {
                if !closed {
                    close(dirfd)
                }
            }

            let bulkResult = readDirectoryBulk(
                dirfd: dirfd,
                dirPath: dirPath,
                dirCanonicalPath: dirCanonicalPath,
                parentName: parentName,
                depth: depth,
                maxDepth: maxDepth,
                normalizedPrefixes: normalizedPrefixes,
                bulkBuffer: bulkBuffer,
                items: &items,
                seenItemPaths: &seenItemPaths,
                visitedCanonicalDirs: &visitedCanonicalDirs,
                queue: &queue,
                onProgress: onProgress,
                shouldCancel: shouldCancel
            )

            switch bulkResult {
            case .completed:
                continue
            case .permissionDenied:
                if Self.shouldRecordInaccessible(path: dirPath, depth: depth, homePath: homePath)
                    && inaccessibleRootSet.insert(dirPath).inserted
                {
                    inaccessibleRoots.append(dirPath)
                }
            case .unsupported:
                // Never mix getattrlistbulk and readdir on the same open descriptor.
                close(dirfd)
                closed = true
                let readdirDenied = readDirectoryFallback(
                    dirPath: dirPath,
                    dirCanonicalPath: dirCanonicalPath,
                    parentName: parentName,
                    depth: depth,
                    maxDepth: maxDepth,
                    normalizedPrefixes: normalizedPrefixes,
                    items: &items,
                    seenItemPaths: &seenItemPaths,
                    visitedCanonicalDirs: &visitedCanonicalDirs,
                    queue: &queue,
                    onProgress: onProgress,
                    shouldCancel: shouldCancel
                )
                if readdirDenied
                    && Self.shouldRecordInaccessible(path: dirPath, depth: depth, homePath: homePath)
                    && inaccessibleRootSet.insert(dirPath).inserted
                {
                    inaccessibleRoots.append(dirPath)
                }
            }
        }
    }

    private enum BulkReadOutcome {
        case completed
        case permissionDenied
        case unsupported
    }

    private func readDirectoryBulk(
        dirfd: Int32,
        dirPath: String,
        dirCanonicalPath: String,
        parentName: String,
        depth: Int,
        maxDepth: Int,
        normalizedPrefixes: [(exact: String, withSlash: String)],
        bulkBuffer: UnsafeMutableRawBufferPointer,
        items: inout [IndexedItem],
        seenItemPaths: inout Set<String>,
        visitedCanonicalDirs: inout Set<String>,
        queue: inout [(path: String, canonicalPath: String, depth: Int)],
        onProgress: (@Sendable (Int) -> Void)?,
        shouldCancel: (@Sendable () -> Bool)?
    ) -> BulkReadOutcome {
        guard let baseAddress = bulkBuffer.baseAddress else {
            return .unsupported
        }

        var attrList = attrlist()
        attrList.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attrList.commonattr =
            attrgroup_t(ATTR_CMN_RETURNED_ATTRS)
            | attrgroup_t(ATTR_CMN_ERROR)
            | attrgroup_t(ATTR_CMN_NAME)
            | attrgroup_t(ATTR_CMN_OBJTYPE)
            | attrgroup_t(ATTR_CMN_MODTIME)
        attrList.fileattr = attrgroup_t(ATTR_FILE_DATALENGTH)

        var totalEntriesSeen = 0

        while items.count < config.maxIndexedItems {
            if shouldCancel?() == true {
                return .completed
            }

            let count = getattrlistbulk(
                dirfd,
                &attrList,
                baseAddress,
                bulkBuffer.count,
                0
            )

            if count == 0 {
                return .completed
            }

            if count < 0 {
                let err = errno
                if err == EINTR {
                    continue
                }
                if err == EPERM || err == EACCES {
                    return .permissionDenied
                }
                if totalEntriesSeen == 0 && (err == ENOTSUP || err == EINVAL || err == EOPNOTSUPP) {
                    return .unsupported
                }
                return .completed
            }

            totalEntriesSeen += Int(count)
            var entryOffset = 0

            for _ in 0..<count {
                guard entryOffset + MemoryLayout<UInt32>.size <= bulkBuffer.count else {
                    return .completed
                }

                let entryLengthRaw = baseAddress.loadUnaligned(
                    fromByteOffset: entryOffset,
                    as: UInt32.self
                )
                let entryLength = Int(entryLengthRaw)
                guard entryLength >= MemoryLayout<UInt32>.size + MemoryLayout<attribute_set_t>.size,
                    entryOffset + entryLength <= bulkBuffer.count
                else {
                    return .completed
                }

                let entryEnd = entryOffset + entryLength
                defer { entryOffset = entryEnd }

                var cursor = entryOffset + MemoryLayout<UInt32>.size

                // ATTR_CMN_RETURNED_ATTRS always immediately follows the length field.
                let returned = baseAddress.loadUnaligned(
                    fromByteOffset: cursor,
                    as: attribute_set_t.self
                )
                cursor += MemoryLayout<attribute_set_t>.size

                // Per getattrlistbulk(2), ATTR_CMN_ERROR immediately follows ATTR_CMN_RETURNED_ATTRS.
                var entryError: UInt32 = 0
                if (returned.commonattr & attrgroup_t(ATTR_CMN_ERROR)) != 0 {
                    guard cursor + MemoryLayout<UInt32>.size <= entryEnd else { continue }
                    entryError = baseAddress.loadUnaligned(
                        fromByteOffset: cursor,
                        as: UInt32.self
                    )
                    cursor += MemoryLayout<UInt32>.size
                }

                // ATTR_CMN_NAME (attrreference_t relative to its own field offset).
                var entryName: String?
                if (returned.commonattr & attrgroup_t(ATTR_CMN_NAME)) != 0 {
                    let nameRefOffset = cursor
                    guard nameRefOffset + MemoryLayout<attrreference_t>.size <= entryEnd else {
                        continue
                    }
                    let nameRef = baseAddress.loadUnaligned(
                        fromByteOffset: nameRefOffset,
                        as: attrreference_t.self
                    )
                    cursor += MemoryLayout<attrreference_t>.size

                    if entryError == 0 {
                        let nameDataStart = nameRefOffset + Int(nameRef.attr_dataoffset)
                        let nameDataLength = Int(nameRef.attr_length)
                        guard nameDataStart >= entryOffset,
                            nameDataLength > 0,
                            nameDataStart + nameDataLength <= entryEnd
                        else {
                            continue
                        }
                        let rawBytes = UnsafeRawBufferPointer(
                            start: baseAddress.advanced(by: nameDataStart),
                            count: nameDataLength
                        )
                        entryName = Self.decodeNullTerminatedUTF8(rawBytes)
                    }
                }

                if entryError != 0 {
                    continue
                }

                guard let name = entryName, !name.isEmpty else {
                    continue
                }

                // ATTR_CMN_OBJTYPE (fsobj_type_t / UInt32).
                var objectType: fsobj_type_t = 0
                if (returned.commonattr & attrgroup_t(ATTR_CMN_OBJTYPE)) != 0 {
                    guard cursor + MemoryLayout<fsobj_type_t>.size <= entryEnd else { continue }
                    objectType = baseAddress.loadUnaligned(
                        fromByteOffset: cursor,
                        as: fsobj_type_t.self
                    )
                    cursor += MemoryLayout<fsobj_type_t>.size
                } else {
                    continue
                }

                // ATTR_CMN_MODTIME (timespec, aligned to 4-byte boundary in attrBuf).
                var modifiedAt: Double = 0
                if (returned.commonattr & attrgroup_t(ATTR_CMN_MODTIME)) != 0 {
                    guard cursor + MemoryLayout<timespec>.size <= entryEnd else { continue }
                    let modTime = baseAddress.loadUnaligned(
                        fromByteOffset: cursor,
                        as: timespec.self
                    )
                    modifiedAt = Self.unixTimestamp(from: modTime)
                    cursor += MemoryLayout<timespec>.size
                }

                // ATTR_FILE_DATALENGTH (off_t, only meaningful for VREG).
                var fileSize: Int64 = 0
                if (returned.fileattr & attrgroup_t(ATTR_FILE_DATALENGTH)) != 0 {
                    guard cursor + MemoryLayout<off_t>.size <= entryEnd else { continue }
                    let rawSize = baseAddress.loadUnaligned(
                        fromByteOffset: cursor,
                        as: off_t.self
                    )
                    if objectType == VREG.rawValue {
                        fileSize = Int64(max(0, rawSize))
                    }
                    cursor += MemoryLayout<off_t>.size
                }

                processEntry(
                    name: name,
                    objectType: objectType,
                    modifiedAt: modifiedAt,
                    fileSize: fileSize,
                    dirPath: dirPath,
                    dirCanonicalPath: dirCanonicalPath,
                    parentName: parentName,
                    depth: depth,
                    maxDepth: maxDepth,
                    normalizedPrefixes: normalizedPrefixes,
                    items: &items,
                    seenItemPaths: &seenItemPaths,
                    visitedCanonicalDirs: &visitedCanonicalDirs,
                    queue: &queue,
                    onProgress: onProgress
                )

                if items.count >= config.maxIndexedItems {
                    return .completed
                }
            }
        }

        return .completed
    }

    private func readDirectoryFallback(
        dirPath: String,
        dirCanonicalPath: String,
        parentName: String,
        depth: Int,
        maxDepth: Int,
        normalizedPrefixes: [(exact: String, withSlash: String)],
        items: inout [IndexedItem],
        seenItemPaths: inout Set<String>,
        visitedCanonicalDirs: inout Set<String>,
        queue: inout [(path: String, canonicalPath: String, depth: Int)],
        onProgress: (@Sendable (Int) -> Void)?,
        shouldCancel: (@Sendable () -> Bool)?
    ) -> Bool {
        let fd = open(dirPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else {
            let err = errno
            return err == EPERM || err == EACCES
        }
        guard let dir = fdopendir(fd) else {
            let err = errno
            close(fd)
            return err == EPERM || err == EACCES
        }
        defer { closedir(dir) }

        while items.count < config.maxIndexedItems {
            if shouldCancel?() == true {
                return false
            }

            errno = 0
            guard let entryPtr = readdir(dir) else {
                let err = errno
                return err == EPERM || err == EACCES
            }

            let name = withUnsafePointer(to: &entryPtr.pointee.d_name) { namePtr -> String in
                let rawPtr = UnsafeRawPointer(namePtr).assumingMemoryBound(to: UInt8.self)
                let length = Int(entryPtr.pointee.d_namlen)
                return Self.decodeNullTerminatedUTF8(UnsafeRawBufferPointer(start: rawPtr, count: length))
            }

            guard !name.isEmpty,
                !Self.ignoredEntryNames.contains(name)
            else {
                continue
            }

            let fullPath = Self.joinPath(parent: dirPath, child: name)
            guard !Self.isPathExcluded(fullPath, prefixes: normalizedPrefixes) else {
                continue
            }

            var st = stat()
            guard lstat(fullPath, &st) == 0 else {
                continue
            }

            let fileType = st.st_mode & S_IFMT
            let objectType: fsobj_type_t
            let fileSize: Int64
            switch fileType {
            case S_IFREG:
                objectType = VREG.rawValue
                fileSize = Int64(max(0, st.st_size))
            case S_IFDIR:
                objectType = VDIR.rawValue
                fileSize = 0
            case S_IFLNK:
                objectType = VLNK.rawValue
                fileSize = 0
            default:
                continue
            }

            processEntry(
                name: name,
                objectType: objectType,
                modifiedAt: Self.unixTimestamp(from: st.st_mtimespec),
                fileSize: fileSize,
                dirPath: dirPath,
                dirCanonicalPath: dirCanonicalPath,
                parentName: parentName,
                depth: depth,
                maxDepth: maxDepth,
                normalizedPrefixes: normalizedPrefixes,
                items: &items,
                seenItemPaths: &seenItemPaths,
                visitedCanonicalDirs: &visitedCanonicalDirs,
                queue: &queue,
                onProgress: onProgress
            )
        }

        return false
    }

    private func processEntry(
        name: String,
        objectType: fsobj_type_t,
        modifiedAt: Double,
        fileSize: Int64,
        dirPath: String,
        dirCanonicalPath: String,
        parentName: String,
        depth: Int,
        maxDepth: Int,
        normalizedPrefixes: [(exact: String, withSlash: String)],
        items: inout [IndexedItem],
        seenItemPaths: inout Set<String>,
        visitedCanonicalDirs: inout Set<String>,
        queue: inout [(path: String, canonicalPath: String, depth: Int)],
        onProgress: (@Sendable (Int) -> Void)?
    ) {
        guard !Self.ignoredEntryNames.contains(name) else {
            return
        }

        let fullPath = Self.joinPath(parent: dirPath, child: name)
        guard !Self.isPathExcluded(fullPath, prefixes: normalizedPrefixes) else {
            return
        }

        switch objectType {
        case VREG.rawValue:
            guard seenItemPaths.insert(fullPath).inserted else { return }
            let item = IndexedItem(
                path: fullPath,
                name: name,
                kind: .file,
                modifiedAt: modifiedAt,
                size: fileSize
            )
            items.append(item)
            if items.count % Self.progressInterval == 0 {
                onProgress?(items.count)
            }

        case VDIR.rawValue:
            guard !isSkippedDirectory(name: name, path: fullPath) else {
                return
            }

            let ext = Self.lowercaseExtension(of: name)
            if ext == "app" {
                guard seenItemPaths.insert(fullPath).inserted else { return }
                let appItem = Self.makeApplicationItem(
                    path: fullPath,
                    bundleName: name,
                    parentName: parentName,
                    modifiedAt: modifiedAt
                )
                items.append(appItem)
                if items.count % Self.progressInterval == 0 {
                    onProgress?(items.count)
                }
                return
            }

            if seenItemPaths.insert(fullPath).inserted {
                let folderItem = IndexedItem(
                    path: fullPath,
                    name: name,
                    kind: .folder,
                    modifiedAt: modifiedAt,
                    size: 0
                )
                items.append(folderItem)
                if items.count % Self.progressInterval == 0 {
                    onProgress?(items.count)
                }
            }

            if !Self.opaqueBundleExtensions.contains(ext) && depth < maxDepth {
                let childCanonical = Self.joinPath(parent: dirCanonicalPath, child: name)
                if visitedCanonicalDirs.insert(childCanonical).inserted {
                    queue.append((path: fullPath, canonicalPath: childCanonical, depth: depth + 1))
                }
            }

        case VLNK.rawValue:
            // Only stat symlinked .app bundles (common in /Applications); never follow directory symlinks.
            guard Self.lowercaseExtension(of: name) == "app" else { return }
            guard let appItem = Self.statApplicationBundle(at: fullPath) else { return }
            guard seenItemPaths.insert(fullPath).inserted else { return }
            items.append(appItem)
            if items.count % Self.progressInterval == 0 {
                onProgress?(items.count)
            }

        default:
            return
        }
    }

    private static func statApplicationBundle(at path: String) -> IndexedItem? {
        var st = stat()
        guard stat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else {
            return nil
        }

        let bundleName = lastPathComponent(of: path)
        let parentPath = parentDirectory(of: path)
        let parentName = lastPathComponent(of: parentPath)

        return makeApplicationItem(
            path: path,
            bundleName: bundleName,
            parentName: parentName,
            modifiedAt: unixTimestamp(from: st.st_mtimespec)
        )
    }

    static func makeApplicationItem(
        path: String,
        bundleName: String,
        parentName: String,
        modifiedAt: Double
    ) -> IndexedItem {
        let displayName = appDisplayName(from: bundleName)
        let lowercaseName = displayName.lowercased()
        let lowercasePath = path.lowercased()
        let charMask =
            PathTokenizer.charMask(for: lowercaseName)
            | PathTokenizer.charMask(for: lowercasePath)

        return IndexedItem(
            id: 0,
            path: path,
            name: displayName,
            lowercaseName: lowercaseName,
            lowercasePath: lowercasePath,
            parentName: parentName,
            ext: "app",
            kind: .application,
            modifiedAt: modifiedAt,
            size: 0,
            charMask: charMask
        )
    }

    private static func appDisplayName(from bundleName: String) -> String {
        if bundleName.count > 4 && bundleName.lowercased().hasSuffix(".app") {
            return String(bundleName.dropLast(4))
        }
        return bundleName
    }

    private static func decodeNullTerminatedUTF8(_ bytes: UnsafeRawBufferPointer) -> String {
        guard !bytes.isEmpty else { return "" }
        let end = bytes.firstIndex(of: 0) ?? bytes.endIndex
        guard end > bytes.startIndex else { return "" }
        return String(decoding: bytes[bytes.startIndex..<end], as: UTF8.self)
    }

    private static func unixTimestamp(from ts: timespec) -> Double {
        Double(ts.tv_sec) + Double(ts.tv_nsec) / 1_000_000_000.0
    }

    private static func shouldRecordInaccessible(path: String, depth: Int, homePath: String) -> Bool {
        if depth == 0 {
            return true
        }
        if !homePath.isEmpty && parentDirectory(of: path) == homePath {
            return true
        }
        return false
    }

    static func isHiddenDirectoryName(_ name: String) -> Bool {
        name.count > 1 && name.hasPrefix(".") && name != ".."
    }

    private func isSkippedDirectory(name: String, path: String) -> Bool {
        if config.excludedDirectoryNames.contains(name) {
            return true
        }
        if config.skipHiddenDirectories
            && Self.isHiddenDirectoryName(name)
            && !normalizedRootSet.contains(path)
        {
            return true
        }
        return false
    }

    static func normalizePath(_ path: String) -> String {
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

    static func normalizeExcludedPrefixes(_ prefixes: [String]) -> [(exact: String, withSlash: String)] {
        prefixes.compactMap { raw in
            let normalized = normalizePath(raw)
            guard !normalized.isEmpty else { return nil }
            let withSlash = normalized == "/" ? "/" : normalized + "/"
            return (exact: normalized, withSlash: withSlash)
        }
    }

    static func isPathExcluded(
        _ path: String,
        prefixes: [(exact: String, withSlash: String)]
    ) -> Bool {
        for prefix in prefixes {
            if path == prefix.exact || path.hasPrefix(prefix.withSlash) {
                return true
            }
        }
        return false
    }

    static func joinPath(parent: String, child: String) -> String {
        if parent == "/" {
            return "/\(child)"
        }
        return "\(parent)/\(child)"
    }

    static func lastPathComponent(of path: String) -> String {
        guard !path.isEmpty, path != "/" else { return "" }
        guard let slashIndex = path.lastIndex(of: "/") else {
            return path
        }
        let nameStart = path.index(after: slashIndex)
        guard nameStart < path.endIndex else { return "" }
        return String(path[nameStart...])
    }

    static func parentDirectory(of path: String) -> String {
        guard !path.isEmpty, path != "/" else { return "" }
        guard let slashIndex = path.lastIndex(of: "/") else {
            return ""
        }
        if slashIndex == path.startIndex {
            return "/"
        }
        return String(path[path.startIndex..<slashIndex])
    }

    static func lowercaseExtension(of name: String) -> String {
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
