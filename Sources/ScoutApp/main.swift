import AppKit
import Foundation
import ScoutCore

private func runSmokeCheck() -> Never {
    do {
        let config = SearchConfig(
            roots: [],
            excludedDirectoryNames: [],
            excludedPathPrefixes: [],
            databasePath: ":memory:",
            maxDepth: 1,
            maxIndexedItems: 100,
            enableVectorSearch: true
        )
        let engine = try SearchEngine(config: config)
        let sample = IndexedItem(
            path: "/Applications/Safari.app",
            name: "Safari",
            kind: .application
        )
        try engine.indexItemsImmediately([sample], embedSynchronously: true)

        final class SmokeBox: @unchecked Sendable {
            var matched = false
        }
        let box = SmokeBox()
        let semaphore = DispatchSemaphore(value: 0)

        Task.detached {
            let response = await engine.search("safari", limit: 5)
            box.matched = response.matches.contains { $0.item.path == sample.path }
            semaphore.signal()
        }

        guard semaphore.wait(timeout: .now() + 10) == .success, box.matched else {
            fputs("SCOUT_SMOKE_FAILED\n", stderr)
            exit(1)
        }

        print("SCOUT_SMOKE_OK")
        exit(0)
    } catch {
        fputs("SCOUT_SMOKE_FAILED: \(error)\n", stderr)
        exit(1)
    }
}

if CommandLine.arguments.contains("--smoke-check") {
    runSmokeCheck()
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
withExtendedLifetime(delegate) {
    app.run()
}
