import Foundation
import Testing
@testable import ScoutCore

@Suite("System Settings Panes Search & Ranking")
struct SystemSettingsSearchSourceTests {
    private static func makeEngine(
        items: [IndexedItem] = [],
        enableSystemSettings: Bool = true,
        catalog: any SystemSettingsCatalog = StaticSystemSettingsCatalog()
    ) throws -> SearchEngine {
        let config = SearchConfig(
            roots: ["/Applications", "/System/Applications"],
            excludedDirectoryNames: [],
            excludedPathPrefixes: [],
            databasePath: ":memory:",
            maxDepth: 4,
            maxIndexedItems: 1000,
            enableVectorSearch: false,
            skipHiddenDirectories: true,
            enableSystemSettings: enableSystemSettings
        )
        let engine = try SearchEngine(
            config: config,
            systemSettingsCatalog: catalog
        )
        if !items.isEmpty {
            try engine.indexItemsImmediately(items, embedSynchronously: false)
        }
        return engine
    }

    @Test("Bluetooth System Setting decisively beats Bluetooth File Exchange.app and files")
    func bluetoothRanksFirst() async throws {
        let items = [
            IndexedItem(
                path: "/System/Applications/Utilities/Bluetooth File Exchange.app",
                name: "Bluetooth File Exchange.app",
                kind: .application
            ),
            IndexedItem(
                path: "/Users/test/Documents/bluetooth.txt",
                name: "bluetooth.txt",
                kind: .file
            ),
            IndexedItem(
                path: "/Users/test/Documents/Bluetooth",
                name: "Bluetooth",
                kind: .file
            ),
        ]
        let engine = try Self.makeEngine(items: items)

        let response = await engine.search("bluetooth", limit: 10)
        let top = try #require(response.matches.first)
        #expect(top.matchSource == .systemSetting)
        #expect(top.item.kind == .systemSetting)
        #expect(top.item.name == "Bluetooth")
        #expect(top.actionURL == "x-apple.systempreferences:com.apple.BluetoothSettings")
        #expect(top.snippet == nil)
        let appMatch = try #require(response.matches.first { $0.item.name == "Bluetooth File Exchange.app" })
        #expect(top.score > appMatch.score)
    }

    @Test("blu prefix puts Bluetooth System Setting above Bluetooth File Exchange.app")
    func bluetoothPrefixRanksFirst() async throws {
        let items = [
            IndexedItem(
                path: "/System/Applications/Utilities/Bluetooth File Exchange.app",
                name: "Bluetooth File Exchange.app",
                kind: .application
            ),
            IndexedItem(
                path: "/Users/test/Documents/blue_notes.md",
                name: "blue_notes.md",
                kind: .file
            ),
        ]
        let engine = try Self.makeEngine(items: items)

        let response = await engine.search("blu", limit: 10)
        let top = try #require(response.matches.first)
        #expect(top.matchSource == .systemSetting)
        #expect(top.item.name == "Bluetooth")
        #expect(top.snippet == nil)
    }

    @Test("date and time matches Date & Time via ampersand equivalence")
    func dateAndTimeEquivalence() async throws {
        let items = [
            IndexedItem(
                path: "/Users/test/Documents/date_notes.txt",
                name: "date_notes.txt",
                kind: .file
            ),
        ]
        let engine = try Self.makeEngine(items: items)

        let response = await engine.search("date and time", limit: 10)
        let top = try #require(response.matches.first)
        #expect(top.matchSource == .systemSetting)
        #expect(top.item.name == "Date & Time")
        #expect(top.actionURL == "x-apple.systempreferences:com.apple.Date-Time-Settings.extension")
        for range in top.matchedRanges {
            #expect(range.lowerBound >= 0 && range.upperBound <= top.item.name.count && range.lowerBound < range.upperBound)
        }
    }

    @Test("privacy and full disk access rank Privacy & Security first with keyword snippet")
    func privacyAndFullDiskAccess() async throws {
        let engine = try Self.makeEngine(items: [
            IndexedItem(
                path: "/Users/test/Documents/privacy_policy.pdf",
                name: "privacy_policy.pdf",
                kind: .file
            ),
        ])

        let privacyTop = try #require((await engine.search("privacy", limit: 10)).matches.first)
        #expect(privacyTop.matchSource == .systemSetting)
        #expect(privacyTop.item.name == "Privacy & Security")
        #expect(privacyTop.snippet == nil)

        let fdaTop = try #require((await engine.search("full disk access", limit: 10)).matches.first)
        #expect(fdaTop.matchSource == .systemSetting)
        #expect(fdaTop.item.name == "Privacy & Security")
        #expect(fdaTop.snippet == "Full Disk Access")
    }

    @Test("wifi and wi-fi rank Wi-Fi first including Unicode hyphen normalization")
    func wifiAndUnicodeHyphen() async throws {
        let engine = try Self.makeEngine(items: [
            IndexedItem(
                path: "/Users/test/Documents/wifi.txt",
                name: "wifi.txt",
                kind: .file
            ),
        ])

        for query in ["wifi", "wi-fi", "wi\u{2011}fi"] {
            let top = try #require((await engine.search(query, limit: 10)).matches.first)
            #expect(top.matchSource == .systemSetting)
            #expect(top.item.name == "Wi-Fi")
        }
    }

    @Test("Short query cal picks Calculator.app and does not falsely match Privacy & Security Calendars keyword")
    func shortQueryGuardProtectsCalculator() async throws {
        let engine = try Self.makeEngine(items: [
            IndexedItem(
                path: "/System/Applications/Calculator.app",
                name: "Calculator.app",
                kind: .application
            ),
        ])

        let response = await engine.search("cal", limit: 10)
        let top = try #require(response.matches.first)
        #expect(top.item.name == "Calculator.app")
        #expect(top.matchSource == .application)
        #expect(!response.matches.contains { $0.item.name == "Privacy & Security" })
    }

    @Test("Exact short acronyms like dns and vpn still match Network settings keyword")
    func exactShortAcronymKeywordMatches() async throws {
        let engine = try Self.makeEngine()

        for query in ["dns", "vpn"] {
            let top = try #require((await engine.search(query, limit: 10)).matches.first)
            #expect(top.matchSource == .systemSetting)
            #expect(top.item.name == "Network")
            #expect(top.snippet?.lowercased() == query)
        }
    }

    @Test("Kind filter prefixes setting:, settings:, and pref: isolate System Settings; app: and file: exclude them")
    func kindFilterPrefixes() async throws {
        let items = [
            IndexedItem(
                path: "/System/Applications/Utilities/Bluetooth File Exchange.app",
                name: "Bluetooth File Exchange.app",
                kind: .application
            ),
            IndexedItem(
                path: "/Users/test/Documents/bluetooth_notes.txt",
                name: "bluetooth_notes.txt",
                kind: .file
            ),
        ]
        let engine = try Self.makeEngine(items: items)

        let settingBlue = await engine.search("setting:blue", limit: 10)
        #expect(!settingBlue.matches.isEmpty)
        #expect(settingBlue.matches.allSatisfy { $0.item.kind == .systemSetting })
        #expect(settingBlue.matches.first?.item.name == "Bluetooth")

        let settingsSound = await engine.search("settings:sound", limit: 10)
        #expect(!settingsSound.matches.isEmpty)
        #expect(settingsSound.matches.allSatisfy { $0.item.kind == .systemSetting })
        #expect(settingsSound.matches.first?.item.name == "Sound")

        let prefDisp = await engine.search("pref:disp", limit: 10)
        #expect(!prefDisp.matches.isEmpty)
        #expect(prefDisp.matches.allSatisfy { $0.item.kind == .systemSetting })
        #expect(prefDisp.matches.first?.item.name == "Displays")

        let appBlue = await engine.search("app:blue", limit: 10)
        #expect(!appBlue.matches.isEmpty)
        #expect(appBlue.matches.allSatisfy { $0.item.kind == .application })

        let fileBlue = await engine.search("file:blue", limit: 10)
        #expect(!fileBlue.matches.isEmpty)
        #expect(fileBlue.matches.allSatisfy { $0.item.kind == .file })
    }

    @Test("Night Shift keyword surfaces Displays pane with snippet")
    func nightShiftSurfacesDisplays() async throws {
        let engine = try Self.makeEngine()
        let top = try #require((await engine.search("night shift", limit: 10)).matches.first)
        #expect(top.matchSource == .systemSetting)
        #expect(top.item.name == "Displays")
        #expect(top.snippet == "Night Shift")
    }

    @Test("SystemSettingsSearchSource does not match bundle parent path ExtensionKit or Library")
    func ignoresBundleParentPath() async throws {
        let source = SystemSettingsSearchSource(catalog: StaticSystemSettingsCatalog())
        #expect(await source.search(query: ParsedQuery("extensionkit"), limit: 10).isEmpty)
        #expect(await source.search(query: ParsedQuery("library"), limit: 10).isEmpty)
        #expect(await source.search(query: ParsedQuery("   "), limit: 10).isEmpty)
    }

    @Test("Recording selection on settings match boosts its frecency score")
    func frecencyBoostsSystemSetting() async throws {
        let engine = try Self.makeEngine()
        let before = try #require((await engine.search("sound", limit: 5)).matches.first)
        #expect(before.frecencyScore == 0)

        engine.recordSelection(query: "sound", match: before)

        let after = try #require((await engine.search("sound", limit: 5)).matches.first)
        #expect(after.item.name == "Sound")
        #expect(after.frecencyScore > 0)
        #expect(after.score > before.score)
    }

    @Test("HybridRanker.merge keeps systemSetting separate from filesystem paths")
    func hybridRankerMergeDoesNotCollide() {
        let sharedPath = "/System/Library/ExtensionKit/Extensions/Bluetooth.appex"
        let fileMatch = SearchMatch(
            id: sharedPath,
            item: IndexedItem(id: 1, path: sharedPath, name: "Bluetooth.appex", kind: .file),
            score: 500,
            matchSource: .filename
        )
        let settingMatch = SearchMatch(
            id: "setting:com.apple.BluetoothSettings",
            item: IndexedItem(id: -1, path: sharedPath, name: "Bluetooth", kind: .systemSetting),
            score: 1000,
            matchSource: .systemSetting,
            actionURL: "x-apple.systempreferences:com.apple.BluetoothSettings"
        )

        let merged = HybridRanker.merge(sourceMatches: [[fileMatch], [settingMatch]], limit: 10)
        #expect(merged.count == 2)
        #expect(merged.first?.matchSource == .systemSetting)
    }

    @Test("SearchConfig default enables System Settings while init defaults to false for test isolation")
    func searchConfigDefaults() {
        #expect(SearchConfig.default().enableSystemSettings == true)

        let isolated = SearchConfig(
            roots: [],
            excludedDirectoryNames: [],
            excludedPathPrefixes: [],
            databasePath: ":memory:",
            maxDepth: 2,
            maxIndexedItems: 10,
            enableVectorSearch: false
        )
        #expect(isolated.enableSystemSettings == false)
    }

    @Test("Live MacOSSystemSettingsCatalog discovers core macOS panes and excludes FollowUpSettingsExtension")
    func liveMacOSCatalogDiscovery() throws {
        let panes = MacOSSystemSettingsCatalog().loadPanes()
        let byID = Dictionary(uniqueKeysWithValues: panes.map { ($0.bundleID, $0) })

        #expect(byID["com.apple.BluetoothSettings"]?.displayName == "Bluetooth")
        #expect(byID["com.apple.Date-Time-Settings.extension"]?.displayName == "Date & Time")
        #expect(byID["com.apple.settings.PrivacySecurity.extension"]?.displayName == "Privacy & Security")
        #expect(byID["com.apple.wifi-settings-extension"]?.displayName == "Wi-Fi")
        #expect(byID["com.apple.Battery-Settings.extension"]?.displayName == "Battery")
        #expect(byID["com.apple.FollowUpSettings.FollowUpSettingsExtension"] == nil)

        // Ensure Unicode hyphens/NBSP are normalized in display names.
        for pane in panes {
            #expect(!pane.displayName.contains("\u{2011}"))
            #expect(!pane.displayName.contains("\u{00A0}"))
            #expect(pane.settingsURL == "x-apple.systempreferences:\(pane.bundleID)")
        }
    }
}
