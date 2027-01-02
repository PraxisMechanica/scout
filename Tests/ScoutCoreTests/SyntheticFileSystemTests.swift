import Foundation
import Testing
@testable import ScoutCore

private final class StatusRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var history: [IndexStatus] = []

    func record(_ status: IndexStatus) {
        lock.withLock {
            history.append(status)
        }
    }

    var statuses: [IndexStatus] {
        lock.withLock { history }
    }
}

@Suite("Synthetic FileSystem End-to-End")
struct SyntheticFileSystemTests {
    private func waitUntil(
        timeout: Duration = .seconds(5),
        pollInterval: Duration = .milliseconds(10),
        _ predicate: @escaping @Sendable () async -> Bool
    ) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            if await predicate() {
                return true
            }
            try? await Task.sleep(for: pollInterval)
        }
        return await predicate()
    }

    private func makeEngine(
        maxIndexedItems: Int = 50_000,
        enableVectorSearch: Bool = true,
        configure: ((InMemoryFileSystem) -> Void)? = nil
    ) throws -> (engine: SearchEngine, fileSystem: InMemoryFileSystem, config: SearchConfig) {
        let (config, fileSystem) = SyntheticDriveFixture.anonymousMacDrive(
            maxIndexedItems: maxIndexedItems,
            enableVectorSearch: enableVectorSearch
        )
        configure?(fileSystem)
        let engine = try SearchEngine(
            config: config,
            crawler: fileSystem,
            watcherFactory: fileSystem
        )
        return (engine, fileSystem, config)
    }

    private func waitForWatchingWithVectors(_ engine: SearchEngine) async -> IndexStatus? {
        let reached = await waitUntil {
            guard case let .watching(totalItems, vectorItems, _) = engine.currentStatus else {
                return false
            }
            return totalItems > 0 && vectorItems == totalItems
        }
        return reached ? engine.currentStatus : nil
    }

    @Test("Full startup crawls synthetic drive, builds trigram and vector indexes, and reaches watching")
    func fullStartupAndWatching() async throws {
        let (engine, _, _) = try makeEngine()
        defer { engine.stop() }

        let recorder = StatusRecorder()
        engine.setStatusHandler { status in
            recorder.record(status)
        }

        await engine.start()
        let finalStatus = try #require(await waitForWatchingWithVectors(engine))

        guard case let .watching(totalItems, vectorItems, inaccessibleRoots) = finalStatus else {
            Issue.record("Expected .watching status, got \(finalStatus)")
            return
        }
        #expect(totalItems > 0)
        #expect(vectorItems == totalItems)
        #expect(engine.trigramIndex.count == totalItems)
        #expect(engine.vectorIndex.count == vectorItems)
        #expect(inaccessibleRoots.isEmpty)

        let dbItems = try engine.database.loadAllItems()
        #expect(dbItems.count == totalItems)

        let seenCrawling = recorder.statuses.contains {
            if case .crawling = $0 { return true }
            return false
        }
        let seenEmbedding = recorder.statuses.contains {
            if case .embedding = $0 { return true }
            return false
        }
        #expect(seenCrawling)
        #expect(seenEmbedding)
    }

    @Test("Synthetic drive enforces exclusion parity for directories and opaque bundles while indexing docs/target")
    func exclusionsParity() async throws {
        let (engine, _, _) = try makeEngine()
        defer { engine.stop() }

        await engine.start()
        _ = try #require(await waitForWatchingWithVectors(engine))

        let indexedPaths = Set(try engine.database.loadAllItems().map(\.path))

        #expect(!indexedPaths.contains("/Users/demo/Projects/scout/.git/config"))
        #expect(!indexedPaths.contains("/Users/demo/Projects/scout/node_modules/pkg/index.js"))
        #expect(!indexedPaths.contains("/Users/demo/Projects/scout/target/debug/bin"))
        #expect(!indexedPaths.contains("/Applications/Safari.app/Contents/Info.plist"))
        #expect(!indexedPaths.contains { $0.contains("/.git/") || $0.contains("/node_modules/") || $0.contains("/target/debug/") })
        #expect(indexedPaths.contains("/Users/demo/Projects/scout/docs/target"))

        let gitResp = await engine.search("config", limit: 20)
        #expect(!gitResp.matches.contains { $0.item.path.contains("/.git/") })

        let nodeResp = await engine.search("index.js", limit: 20)
        #expect(!nodeResp.matches.contains { $0.item.path.contains("/node_modules/") })

        let targetResp = await engine.search("file:target", limit: 20)
        #expect(targetResp.matches.contains { $0.item.path == "/Users/demo/Projects/scout/docs/target" })
        #expect(!targetResp.matches.contains { $0.item.path.contains("/target/debug/") })
    }

    @Test("Hybrid search handles fuzzy acronyms, typos, offline semantics, and kind prefix filters")
    func hybridSearchOnSyntheticDrive() async throws {
        let (engine, _, _) = try makeEngine()
        defer { engine.stop() }

        await engine.start()
        _ = try #require(await waitForWatchingWithVectors(engine))

        // Fuzzy acronym: "txrt" -> Tax_Return_2025.pdf
        let acronymResp = await engine.search("txrt", limit: 10)
        #expect(acronymResp.matches.first?.item.name == "Tax_Return_2025.pdf")

        // Typo: "fierfox" -> Firefox
        let typoResp = await engine.search("fierfox", limit: 10)
        #expect(typoResp.matches.first?.item.name == "Firefox")
        #expect(typoResp.matches.first?.item.kind == .application)

        // Offline semantic: "finances" -> Q4_Budget_2025.xlsx / Monthly_Expenses_2025.csv
        let semanticResp = await engine.search("finances", limit: 10)
        let semanticFinancePaths = Set(semanticResp.matches.map(\.item.path))
        #expect(
            semanticFinancePaths.contains("/Users/demo/Documents/Finance/Q4_Budget_2025.xlsx")
                || semanticFinancePaths.contains("/Users/demo/Documents/Finance/Monthly_Expenses_2025.csv")
        )
        let budgetMatch = try #require(
            semanticResp.matches.first {
                $0.item.name == "Q4_Budget_2025.xlsx" || $0.item.name == "Monthly_Expenses_2025.csv"
            }
        )
        #expect(budgetMatch.semanticScore > 0)

        // Prefix filter: app:ter -> Terminal
        let appResp = await engine.search("app:ter", limit: 10)
        #expect(!appResp.matches.isEmpty)
        #expect(appResp.matches.allSatisfy { $0.item.kind == .application })
        #expect(appResp.matches.first?.item.name == "Terminal")

        // Prefix filter: dir:fin -> Finance
        let dirResp = await engine.search("dir:fin", limit: 10)
        #expect(!dirResp.matches.isEmpty)
        #expect(dirResp.matches.allSatisfy { $0.item.kind == .folder })
        #expect(dirResp.matches.first?.item.name == "Finance")

        // Prefix filter: file:arch -> Architecture_Notes.md
        let fileResp = await engine.search("file:arch", limit: 10)
        #expect(!fileResp.matches.isEmpty)
        #expect(fileResp.matches.allSatisfy { $0.item.kind == .file })
        #expect(fileResp.matches.first?.item.name == "Architecture_Notes.md")
    }

    @Test("Live incremental watcher handles add, update, rename, delete, and directory rescan")
    func liveIncrementalWatcher() async throws {
        let (engine, fileSystem, _) = try makeEngine()
        defer { engine.stop() }

        await engine.start()
        _ = try #require(await waitForWatchingWithVectors(engine))

        let initialItemCount = engine.trigramIndex.count
        let initialVectorCount = engine.vectorIndex.count

        // 1. Add a new file and confirm lexical + semantic indexing.
        let addedPath = "/Users/demo/Documents/Finance/Annual_Forecast_2026.xlsx"
        fileSystem.addFile(at: addedPath, size: 65_536, modifiedAt: 1_765_100_000)

        let addedVisible = await waitUntil {
            let resp = await engine.search("Annual_Forecast_2026", limit: 10)
            return resp.matches.first?.item.path == addedPath && engine.vectorIndex.count == initialVectorCount + 1
        }
        #expect(addedVisible)
        #expect(engine.trigramIndex.count == initialItemCount + 1)

        let semanticAddedResp = await engine.search("finances", limit: 20)
        let semanticAddedMatch = try #require(semanticAddedResp.matches.first { $0.item.path == addedPath })
        #expect(semanticAddedMatch.semanticScore > 0)

        // 2. Update the file metadata and verify DB and index reflect it.
        fileSystem.updateFile(at: addedPath, size: 98_304, modifiedAt: 1_765_200_000)
        let updatedVisible = await waitUntil {
            let resp = await engine.search("Annual_Forecast_2026", limit: 5)
            guard let item = resp.matches.first?.item else { return false }
            return item.path == addedPath && item.size == 98_304 && item.modifiedAt == 1_765_200_000
        }
        #expect(updatedVisible)

        // 3. Rename the file and confirm old path disappears while new path ranks #1.
        let renamedPath = "/Users/demo/Documents/Finance/Final_Revenue_Plan_2026.xlsx"
        fileSystem.renamePath(from: addedPath, to: renamedPath)

        let renameVisible = await waitUntil {
            let oldResp = await engine.search("Annual_Forecast_2026", limit: 10)
            let newResp = await engine.search("Final_Revenue_Plan_2026", limit: 10)
            let oldGone = !oldResp.matches.contains { $0.item.path == addedPath }
            let newIsFirst = newResp.matches.first?.item.path == renamedPath
            return oldGone && newIsFirst
        }
        #expect(renameVisible)
        let oldPathAfterRename = await engine.search("Annual_Forecast_2026", limit: 10)
        #expect(!oldPathAfterRename.matches.contains { $0.item.path == addedPath })
        let newPathAfterRename = await engine.search("Final_Revenue_Plan_2026", limit: 10)
        #expect(newPathAfterRename.matches.first?.item.path == renamedPath)

        // 4. Delete the renamed file and verify eviction from search results and vectorIndex.
        fileSystem.removePath(renamedPath)
        let removeVisible = await waitUntil {
            let resp = await engine.search("Final_Revenue_Plan_2026", limit: 10)
            let gone = !resp.matches.contains { $0.item.path == renamedPath }
            return gone && engine.vectorIndex.count == initialVectorCount && engine.trigramIndex.count == initialItemCount
        }
        #expect(removeVisible)
        #expect(engine.vectorIndex.count == initialVectorCount)
        #expect(engine.trigramIndex.count == initialItemCount)
        let dbPathsAfterDelete = Set(try engine.database.loadAllItems().map(\.path))
        #expect(!dbPathsAfterDelete.contains(renamedPath))

        // 5. Trigger directory rescan and confirm subtree stays consistent in trigram + vector indexes.
        fileSystem.triggerDirectoryRescan(at: "/Users/demo/Notes")
        let rescanSettled = await waitUntil {
            let resp = await engine.search("Quarterly_Roadmap.md", limit: 5)
            return resp.matches.first?.item.path == "/Users/demo/Notes/Quarterly_Roadmap.md"
                && engine.trigramIndex.count == initialItemCount
                && engine.vectorIndex.count == initialVectorCount
        }
        #expect(rescanSettled)
    }

    @Test("Simulated Full Disk Access denial reports inaccessibleRoots and skips denied subtree")
    func simulatedInaccessibleRoots() async throws {
        let (engine, _, _) = try makeEngine { fileSystem in
            fileSystem.addFile(at: "/Users/demo/Desktop/Protected_Note.txt", size: 1_024)
            fileSystem.setInaccessibleRoots(["/Users/demo/Desktop"])
        }
        defer { engine.stop() }

        await engine.start()
        let finalStatus = try #require(await waitForWatchingWithVectors(engine))

        guard case let .watching(_, _, inaccessibleRoots) = finalStatus else {
            Issue.record("Expected .watching status, got \(finalStatus)")
            return
        }
        #expect(inaccessibleRoots.contains("/Users/demo/Desktop"))

        let deniedResp = await engine.search("Protected_Note.txt", limit: 10)
        #expect(!deniedResp.matches.contains { $0.item.path == "/Users/demo/Desktop/Protected_Note.txt" })
        #expect(!Set(try engine.database.loadAllItems().map(\.path)).contains("/Users/demo/Desktop/Protected_Note.txt"))
    }

    @Test("maxIndexedItems cap applies to both initial crawl and incremental watcher inserts")
    func maxIndexedItemsCap() async throws {
        let cap = 10
        let (engine, fileSystem, _) = try makeEngine(maxIndexedItems: cap)
        defer { engine.stop() }

        await engine.start()
        let finalStatus = try #require(await waitForWatchingWithVectors(engine))

        guard case let .watching(totalItems, vectorItems, _) = finalStatus else {
            Issue.record("Expected .watching status, got \(finalStatus)")
            return
        }
        #expect(totalItems == cap)
        #expect(vectorItems <= cap)
        #expect(engine.trigramIndex.count == cap)
        #expect(try engine.database.loadAllItems().count == cap)

        // Adding new files beyond cap must not increase indexed count.
        let overflowPath = "/Users/demo/Notes/Overflow_Document_One.md"
        let overflowPathTwo = "/Users/demo/Notes/Overflow_Document_Two.md"
        fileSystem.addFile(at: overflowPath, size: 512)
        fileSystem.addFile(at: overflowPathTwo, size: 512)

        // Wait briefly for the watcher eventQueue to process both batches.
        try? await Task.sleep(for: .milliseconds(150))

        #expect(engine.trigramIndex.count == cap)
        #expect(engine.vectorIndex.count <= cap)
        #expect(try engine.database.loadAllItems().count == cap)

        let overflowResp = await engine.search("Overflow_Document", limit: 10)
        #expect(!overflowResp.matches.contains { $0.item.path == overflowPath || $0.item.path == overflowPathTwo })
        let dbPathsAtCap = Set(try engine.database.loadAllItems().map(\.path))
        #expect(!dbPathsAtCap.contains(overflowPath))
        #expect(!dbPathsAtCap.contains(overflowPathTwo))
    }

    @Test("Clean teardown stops watcher so subsequent filesystem mutations are ignored")
    func cleanTeardown() async throws {
        let (engine, fileSystem, _) = try makeEngine()

        await engine.start()
        _ = try #require(await waitForWatchingWithVectors(engine))

        let countBeforeStop = engine.trigramIndex.count
        let vectorsBeforeStop = engine.vectorIndex.count

        engine.stop()

        let postStopPath = "/Users/demo/Notes/After_Stop_File.md"
        fileSystem.addFile(at: postStopPath, size: 256)
        try? await Task.sleep(for: .milliseconds(100))

        #expect(engine.trigramIndex.count == countBeforeStop)
        #expect(engine.vectorIndex.count == vectorsBeforeStop)
        let afterStopResp = await engine.search("After_Stop_File", limit: 10)
        #expect(!afterStopResp.matches.contains { $0.item.path == postStopPath })
        #expect(!Set(try engine.database.loadAllItems().map(\.path)).contains(postStopPath))
    }

    private func makeTempDatabasePath() -> String {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("scout-warm-restart-\(UUID().uuidString).sqlite")
            .path
    }

    private func removeTempDatabaseFiles(at path: String) {
        let fileManager = FileManager.default
        for suffix in ["", "-wal", "-shm"] {
            try? fileManager.removeItem(atPath: path + suffix)
        }
    }

    @Test("Warm restart skips full crawl and replays missed filesystem mutations")
    func warmRestartSkipsFullCrawlAndReplaysMissedMutations() async throws {
        let dbPath = makeTempDatabasePath()
        defer { removeTempDatabaseFiles(at: dbPath) }

        let (config, fileSystem) = SyntheticDriveFixture.anonymousMacDrive(databasePath: dbPath)

        // Start Engine 1, wait until fully indexed & vectorized, then stop.
        let engine1 = try SearchEngine(
            config: config,
            crawler: fileSystem,
            watcherFactory: fileSystem
        )
        await engine1.start()
        _ = try #require(await waitForWatchingWithVectors(engine1))
        #expect(fileSystem.crawlCallCount == 1)
        engine1.stop()

        // Mutate the synthetic drive while Scout is stopped.
        let offlineAddedPath = "/Users/demo/Documents/Finance/Offline_Added_Budget.xlsx"
        let offlineRemovedPath = "/Users/demo/Downloads/Design_Spec_v2.pdf"
        fileSystem.addFile(at: offlineAddedPath, size: 32_768, modifiedAt: 1_765_300_000)
        fileSystem.removePath(offlineRemovedPath)

        // Start Engine 2 against the same SQLite database and synthetic filesystem.
        let engine2 = try SearchEngine(
            config: config,
            crawler: fileSystem,
            watcherFactory: fileSystem
        )
        defer { engine2.stop() }
        await engine2.start()

        let caughtUp = await waitUntil {
            guard case let .watching(totalItems, vectorItems, _) = engine2.currentStatus,
                  totalItems > 0,
                  vectorItems == totalItems
            else {
                return false
            }
            let addedResp = await engine2.search("Offline_Added_Budget", limit: 10)
            let removedResp = await engine2.search("Design_Spec_v2.pdf", limit: 10)
            let addedFound = addedResp.matches.first?.item.path == offlineAddedPath
            let removedGone = !removedResp.matches.contains { $0.item.path == offlineRemovedPath }
            return addedFound && removedGone
        }
        #expect(caughtUp)
        #expect(fileSystem.crawlCallCount == 1)

        // Verify lexical hit and vectorization of the offline-added file.
        let lexicalAdded = await engine2.search("Offline_Added_Budget", limit: 10)
        #expect(lexicalAdded.matches.first?.item.path == offlineAddedPath)

        let semanticAdded = await engine2.search("finances", limit: 20)
        let semanticMatch = try #require(semanticAdded.matches.first { $0.item.path == offlineAddedPath })
        #expect(semanticMatch.semanticScore > 0)

        // Verify deleted file is gone from both search results and persistent DB.
        let removedResp = await engine2.search("Design_Spec_v2.pdf", limit: 10)
        #expect(!removedResp.matches.contains { $0.item.path == offlineRemovedPath })
        let dbPaths = Set(try engine2.database.loadAllItems().map(\.path))
        #expect(dbPaths.contains(offlineAddedPath))
        #expect(!dbPaths.contains(offlineRemovedPath))
    }

    @Test("Config change invalidates stored fingerprint and triggers full crawl on restart")
    func configChangeInvalidatesFingerprintAndTriggersFullCrawl() async throws {
        let dbPath = makeTempDatabasePath()
        defer { removeTempDatabaseFiles(at: dbPath) }

        let (config1, fileSystem) = SyntheticDriveFixture.anonymousMacDrive(databasePath: dbPath)

        let engine1 = try SearchEngine(
            config: config1,
            crawler: fileSystem,
            watcherFactory: fileSystem
        )
        await engine1.start()
        _ = try #require(await waitForWatchingWithVectors(engine1))
        #expect(fileSystem.crawlCallCount == 1)
        engine1.stop()

        var updatedExclusions = config1.excludedDirectoryNames
        updatedExclusions.insert("build_artifacts")
        let config2 = SearchConfig(
            roots: config1.roots,
            excludedDirectoryNames: updatedExclusions,
            excludedPathPrefixes: config1.excludedPathPrefixes,
            databasePath: dbPath,
            maxDepth: config1.maxDepth,
            maxIndexedItems: config1.maxIndexedItems,
            enableVectorSearch: config1.enableVectorSearch
        )

        let engine2 = try SearchEngine(
            config: config2,
            crawler: fileSystem,
            watcherFactory: fileSystem
        )
        defer { engine2.stop() }
        await engine2.start()
        _ = try #require(await waitForWatchingWithVectors(engine2))
        #expect(fileSystem.crawlCallCount == 2)
    }

    @Test("App bundle root indexes as one application without recursing while nested Applications root crawls cleanly")
    func appBundleRootAndNestedApplicationsRoot() async throws {
        let finderRoot = "/System/Library/CoreServices/Finder.app"
        let finderAppsRoot = "/System/Library/CoreServices/Finder.app/Contents/Applications"
        let coreAppsRoot = "/System/Library/CoreServices/Applications"
        let config = SearchConfig(
            roots: [coreAppsRoot, finderAppsRoot, finderRoot],
            excludedDirectoryNames: SearchConfig.default().excludedDirectoryNames,
            excludedPathPrefixes: [],
            databasePath: ":memory:",
            maxDepth: 4,
            maxIndexedItems: 1_000,
            enableVectorSearch: false
        )
        let fs = InMemoryFileSystem(config: config)
        fs.addApplication(at: finderRoot)
        fs.addFile(at: "\(finderRoot)/Contents/Info.plist", size: 1_024)
        fs.addFile(at: "\(finderRoot)/Contents/MacOS/Finder", size: 65_536)
        fs.addApplication(at: "\(finderAppsRoot)/AirDrop.app")
        fs.addApplication(at: "\(coreAppsRoot)/Keychain Access.app")

        let engine = try SearchEngine(config: config, crawler: fs, watcherFactory: fs)
        defer { engine.stop() }
        await engine.start()
        _ = try #require(await waitUntil {
            if case let .watching(totalItems, _, _) = engine.currentStatus {
                return totalItems == 3
            }
            return false
        })

        let paths = Set(try engine.database.loadAllItems().map(\.path))
        #expect(paths == [
            finderRoot,
            "\(finderAppsRoot)/AirDrop.app",
            "\(coreAppsRoot)/Keychain Access.app",
        ])

        // Rescanning the Finder.app bundle root must keep both Finder.app and nested AirDrop.app intact.
        fs.triggerDirectoryRescan(at: finderRoot)
        try? await Task.sleep(for: .milliseconds(100))
        let pathsAfterRescan = Set(try engine.database.loadAllItems().map(\.path))
        #expect(pathsAfterRescan == paths)

        // Verify live APFSCrawler handles Finder.app and Finder.app/Contents/Applications on macOS.
        let fm = FileManager.default
        if fm.fileExists(atPath: finderRoot) && fm.fileExists(atPath: finderAppsRoot) {
            let liveConfig = SearchConfig(
                roots: [finderAppsRoot, finderRoot],
                excludedDirectoryNames: SearchConfig.default().excludedDirectoryNames,
                excludedPathPrefixes: [],
                databasePath: ":memory:",
                maxDepth: 2,
                maxIndexedItems: 200,
                enableVectorSearch: false
            )
            let crawled = APFSCrawler(config: liveConfig).crawl()
            #expect(crawled.inaccessibleRoots.isEmpty)
            let livePaths = Set(crawled.items.map(\.path))
            #expect(livePaths.contains(finderRoot))
            #expect(livePaths.contains("\(finderAppsRoot)/AirDrop.app"))
            #expect(!livePaths.contains("\(finderRoot)/Contents/Info.plist"))
            #expect(!livePaths.contains("\(finderRoot)/Contents/MacOS/Finder"))
            let finderItem = try #require(crawled.items.first { $0.path == finderRoot })
            #expect(finderItem.kind == .application)
            #expect(finderItem.name == "Finder")
        }
    }
}
