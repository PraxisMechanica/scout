import Foundation
import Testing
@testable import ScoutCore

@Suite("Spotlight Noise Filtering, Relevance Ranking, and OOV Semantic Guard")
struct SpotlightRelevanceAndOOVTests {
    @Test("NSMetadataSpotlightBackend.isNoisePath excludes internal Library and dot-dir paths while keeping user-facing locations")
    func spotlightNoisePathFiltering() {
        let excludedPaths = [
            "/Users/test/Library/Application Support/CrashReporter/Intervals_123.plist",
            "/Users/test/Library/Application Support/BraveSoftware/Brave-Browser/Default/list.txt",
            "/Users/test/Library/Caches/com.apple.Safari/Cache.db",
            "/Users/test/Library/Containers/com.apple.Notes/Data/notes.db",
            "/Users/test/Library/Logs/DiagnosticReports/app.ips",
            "/Users/test/Library/Preferences/com.apple.finder.plist",
            "/System/Library/CoreServices/Finder.app",
            "/Library/Preferences/SystemConfiguration/preferences.plist",
            "/Users/test/repo/.git/config",
            "/Users/test/app/.venv/lib/foo.py",
            "/Users/test/web/node_modules/pkg/index.js",
            "/Users/test/project/__pycache__/module.cpython-312.pyc",
            "/Users/test/rust/target/debug/scout",
            "/Users/test/rust/target/release/scout",
        ]
        for path in excludedPaths {
            #expect(
                NSMetadataSpotlightBackend.isNoisePath(path),
                "Expected noise path to be excluded: \(path)"
            )
        }

        let keptPaths = [
            "/Users/test/Library/Mail/V10/Message.emlx",
            "/Users/test/Library/Mobile Documents/com~apple~CloudDocs/Budget.xlsx",
            "/Users/test/Library/CloudStorage/GoogleDrive/Plan.pdf",
            "/Users/test/.zshrc",
            "/Users/test/Code/privacy-and-operational-controls.md",
            "/Applications/Safari.app",
        ]
        for path in keptPaths {
            #expect(
                !NSMetadataSpotlightBackend.isNoisePath(path),
                "Expected user-facing path to be kept: \(path)"
            )
        }
    }

    @Test("rankSpotlightCandidates strips noise and ranks display-name matches above content-only hits")
    func spotlightRelevanceRanking() throws {
        let candidates = [
            SpotlightCandidate(
                path: "/Users/test/Library/Application Support/CrashReporter/Intervals_999.plist",
                displayName: "Intervals_999.plist",
                kind: .file,
                modifiedAt: 2_000_000_000,
                kindLabel: "Property List",
                contentRelevance: 1.0
            ),
            SpotlightCandidate(
                path: "/Users/test/Library/Application Support/BraveSoftware/Brave-Browser/list.txt",
                displayName: "list.txt",
                kind: .file,
                modifiedAt: 1_999_999_999,
                kindLabel: "Plain Text",
                contentRelevance: 1.0
            ),
            SpotlightCandidate(
                path: "/Users/test/Code/README.md",
                displayName: "README.md",
                kind: .file,
                modifiedAt: 1_900_000_000,
                kindLabel: "Markdown",
                contentRelevance: 0.9
            ),
            SpotlightCandidate(
                path: "/Users/test/Code/SpotlightHotkeyHelper.swift",
                displayName: "SpotlightHotkeyHelper.swift",
                kind: .file,
                modifiedAt: 1_890_000_000,
                kindLabel: "Swift Source",
                contentRelevance: 0.85
            ),
            SpotlightCandidate(
                path: "/Users/test/Code/privacy-and-operational-controls.md",
                displayName: "privacy-and-operational-controls.md",
                kind: .file,
                modifiedAt: 1_500_000_000,
                kindLabel: "Markdown",
                contentRelevance: 0.4
            ),
            SpotlightCandidate(
                path: "/Users/test/Code/privacy-and-operational-controls",
                displayName: "privacy-and-operational-controls",
                kind: .folder,
                modifiedAt: 1_400_000_000,
                kindLabel: "Folder",
                contentRelevance: 0.35
            ),
        ]

        let results = NSMetadataSpotlightBackend.rankSpotlightCandidates(
            candidates,
            query: ParsedQuery("privacy"),
            limit: 10
        )

        let paths = results.map(\.item.path)
        #expect(!paths.contains { $0.contains("CrashReporter") })
        #expect(!paths.contains { $0.contains("BraveSoftware") })
        #expect(results.count == 4)

        let topTwoNames = Set(results.prefix(2).map(\.item.name))
        #expect(
            topTwoNames == [
                "privacy-and-operational-controls.md",
                "privacy-and-operational-controls",
            ]
        )
        #expect(results[0].matchSource == .filename)
        #expect(results[1].matchSource == .filename)
        #expect(results[2].matchSource == .fileContent)
        #expect(results[3].matchSource == .fileContent)
        #expect(results[0].score > results[2].score)
        #expect(results[1].score > results[2].score)

        // Default timeout is snappy.
        let backend = NSMetadataSpotlightBackend()
        #expect(backend.timeoutSeconds <= 0.7)
    }

    @Test("HybridWordEmbedder OOV semantic guard eliminates hash collisions while preserving real semantic and typo matches")
    func oovSemanticCollisionRegression() async throws {
        let embedder = HybridWordEmbedder()
        let config = SearchConfig(
            roots: ["/Users/test"],
            excludedDirectoryNames: [],
            excludedPathPrefixes: [],
            databasePath: ":memory:",
            maxDepth: 6,
            maxIndexedItems: 100,
            enableVectorSearch: true
        )
        let engine = try SearchEngine(config: config, embedder: embedder)

        let items = [
            IndexedItem(
                id: 1,
                path: "/System/Applications/Utilities/Bluetooth File Exchange.app",
                kind: .application
            ),
            IndexedItem(
                id: 2,
                path: "/Users/test/pgdata/base/16384/17431",
                kind: .file
            ),
            IndexedItem(
                id: 3,
                path: "/Users/test/pgdata/base/1/174",
                kind: .file
            ),
            IndexedItem(
                id: 4,
                path: "/Users/test/project/src",
                kind: .folder
            ),
            IndexedItem(
                id: 5,
                path: "/Users/test/cli/auth_minimax.py",
                kind: .file
            ),
            IndexedItem(
                id: 6,
                path: "/Users/test/Finance/Q4_Budget_2025.xlsx",
                kind: .file
            ),
            IndexedItem(
                id: 7,
                path: "/Users/test/infra/kubernetes_deploy.yaml",
                kind: .file
            ),
        ]

        try engine.indexItemsImmediately(items, embedSynchronously: true)

        // 1. OOV query "bluetooth": Bluetooth File Exchange matches; bogus semantic hash collisions do not.
        let bluetoothResponse = await engine.search("bluetooth", limit: 25)
        let bluetoothNames = Set(bluetoothResponse.matches.map(\.item.name))
        #expect(bluetoothNames.contains("Bluetooth File Exchange.app"))
        #expect(!bluetoothNames.contains("17431"))
        #expect(!bluetoothNames.contains("174"))
        #expect(!bluetoothNames.contains("src"))
        #expect(!bluetoothNames.contains("auth_minimax.py"))

        // Verify hasSemanticSignal distinguishes in-vocab vs OOV queries cleanly.
        let financeVec = try #require(embedder.embed(text: "finances"))
        let bluetoothVec = try #require(embedder.embed(text: "bluetooth"))
        #expect(HybridWordEmbedder.hasSemanticSignal(in: financeVec))
        #expect(!HybridWordEmbedder.hasSemanticSignal(in: bluetoothVec))

        // 2. In-vocabulary semantic query "finances": Q4_Budget_2025.xlsx still surfaces semantically.
        let financeResponse = await engine.search("finances", limit: 25)
        let budgetMatch = financeResponse.matches.first { $0.item.name == "Q4_Budget_2025.xlsx" }
        #expect(budgetMatch != nil)
        #expect(budgetMatch?.matchSource == .semanticFilename)
        let financeNames = Set(financeResponse.matches.map(\.item.name))
        #expect(!financeNames.contains("17431"))
        #expect(!financeNames.contains("174"))

        // 3. OOV typo query "kubernets": kubernetes_deploy.yaml still matches.
        let k8sResponse = await engine.search("kubernets", limit: 25)
        #expect(k8sResponse.matches.contains { $0.item.name == "kubernetes_deploy.yaml" })
    }
}
