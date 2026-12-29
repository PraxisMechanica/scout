import Foundation
import Testing
@testable import ScoutCore

@Suite("System Settings Panes Search & Ranking")
struct SystemSettingsSearchSourceTests {
    private static func makeEngine(
        items: [IndexedItem] = [],
        enableSystemSettings: Bool = true,
        enableVectorSearch: Bool = false,
        catalog: any SystemSettingsCatalog = StaticSystemSettingsCatalog()
    ) throws -> SearchEngine {
        let config = SearchConfig(
            roots: ["/Applications", "/System/Applications"],
            excludedDirectoryNames: [],
            excludedPathPrefixes: [],
            databasePath: ":memory:",
            maxDepth: 4,
            maxIndexedItems: 1000,
            enableVectorSearch: enableVectorSearch,
            skipHiddenDirectories: true,
            enableSystemSettings: enableSystemSettings
        )
        let engine = try SearchEngine(
            config: config,
            systemSettingsCatalog: catalog
        )
        if !items.isEmpty {
            try engine.indexItemsImmediately(items, embedSynchronously: enableVectorSearch)
        }
        return engine
    }

    // MARK: - H5: Empty-query and multi-source tie-break ordering

    @Test("H5: empty query with enableSystemSettings preserves app-first ordering")
    func emptyQueryPreservesAppFirstOrdering() async throws {
        let items = [
            IndexedItem(path: "/Users/test/Documents/174", name: "174", kind: .file, modifiedAt: 100),
            IndexedItem(path: "/Users/test/Documents/17431", name: "17431", kind: .file, modifiedAt: 100),
            IndexedItem(path: "/Users/test/Code/auth_minimax.py", name: "auth_minimax.py", kind: .file, modifiedAt: 100),
            IndexedItem(path: "/Users/test/Code/kubernetes_deploy.yaml", name: "kubernetes_deploy.yaml", kind: .file, modifiedAt: 100),
            IndexedItem(path: "/Users/test/Docs/Q4_Budget_2025.xlsx", name: "Q4_Budget_2025.xlsx", kind: .file, modifiedAt: 100),
            IndexedItem(path: "/Users/test/Code/src", name: "src", kind: .folder, modifiedAt: 100),
            IndexedItem(
                path: "/System/Applications/Utilities/Bluetooth File Exchange.app",
                name: "Bluetooth File Exchange.app",
                kind: .application,
                modifiedAt: 50
            ),
        ]
        let disabledEngine = try Self.makeEngine(items: items, enableSystemSettings: false)
        let enabledEngine = try Self.makeEngine(items: items, enableSystemSettings: true)

        let disabledOrder = (await disabledEngine.search("", limit: 10)).matches.map(\.item.name)
        let enabledOrder = (await enabledEngine.search("", limit: 10)).matches.map(\.item.name)

        #expect(enabledOrder.first == "Bluetooth File Exchange.app")
        #expect(enabledOrder == disabledOrder)
    }

    @Test("H5: HybridRanker.merge preserves kind==application and modifiedAt desc tie-breakers")
    func hybridRankerMergePreservesTieBreakers() {
        let olderShort = SearchMatch(
            id: "/Users/test/z.pdf",
            item: IndexedItem(id: 1, path: "/Users/test/z.pdf", name: "z.pdf", kind: .file, modifiedAt: 100),
            score: 500,
            lexicalScore: 500,
            matchSource: .filename
        )
        let newerLong = SearchMatch(
            id: "/Users/test/review-of-accounts.pdf",
            item: IndexedItem(
                id: 2,
                path: "/Users/test/review-of-accounts.pdf",
                name: "review-of-accounts.pdf",
                kind: .file,
                modifiedAt: 900
            ),
            score: 500,
            lexicalScore: 500,
            matchSource: .filename
        )
        let appSameScore = SearchMatch(
            id: "/Applications/AlphaLauncher.app",
            item: IndexedItem(
                id: 3,
                path: "/Applications/AlphaLauncher.app",
                name: "AlphaLauncher.app",
                kind: .application,
                modifiedAt: 50
            ),
            score: 500,
            lexicalScore: 500,
            matchSource: .application
        )

        let merged = HybridRanker.merge(sourceMatches: [[olderShort], [newerLong], [appSameScore]], limit: 10)
        #expect(merged.map(\.item.name) == [
            "AlphaLauncher.app",
            "review-of-accounts.pdf",
            "z.pdf",
        ])
    }

    // MARK: - Live 49-pane MacOSSystemSettingsCatalog tests (H6, M4, M6, M7)

    @Test("H6/M5 live catalog: privacy ranks Privacy & Security #1, real file #2, and caps incidental boosts even after 7 Spotlight selections")
    func liveCatalogPrivacyRanksFileAboveIncidentalPanes() async throws {
        let liveCatalog = MacOSSystemSettingsCatalog(isPortableMac: true, preferredLanguages: ["en"])
        let items = [
            IndexedItem(
                path: "/Users/test/Documents/privacy-and-operational-controls.md",
                name: "privacy-and-operational-controls.md",
                kind: .file
            ),
        ]
        let engine = try Self.makeEngine(items: items, enableVectorSearch: true, catalog: liveCatalog)

        let response = await engine.search("privacy", limit: 30)
        let names = response.matches.map(\.item.name)
        #expect(names.count >= 5)
        #expect(names[0] == "Privacy & Security")
        #expect(response.matches[0].matchSource == .systemSetting)
        #expect(names[1] == "privacy-and-operational-controls.md")
        #expect(response.matches[1].matchSource == .filename)

        let fileRank = try #require(names.firstIndex(of: "privacy-and-operational-controls.md"))
        let expectedIncidentals = ["Wallpaper", "Spotlight", "Screen Time"]
        for incidental in expectedIncidentals {
            let incidentalRank = try #require(names.firstIndex(of: incidental))
            #expect(fileRank < incidentalRank)
            #expect(response.matches[incidentalRank].score <= 440.0)
        }
        if let gameCenterRank = names.firstIndex(of: "Game Center") {
            #expect(fileRank < gameCenterRank)
            #expect(response.matches[gameCenterRank].score <= 440.0)
        }

        // Record 7 unrelated selections of Spotlight and confirm its incidental "privacy"
        // hit stays strictly below privacy-and-operational-controls.md.
        let spotlightTop = try #require((await engine.search("spotlight", limit: 5)).matches.first)
        #expect(spotlightTop.item.name == "Spotlight")
        for _ in 0..<7 {
            engine.recordSelection(query: "spotlight", match: spotlightTop)
        }

        let afterBoost = await engine.search("privacy", limit: 30)
        let afterNames = afterBoost.matches.map(\.item.name)
        #expect(afterNames[0] == "Privacy & Security")
        let afterFileRank = try #require(afterNames.firstIndex(of: "privacy-and-operational-controls.md"))
        let afterSpotlightRank = try #require(afterNames.firstIndex(of: "Spotlight"))
        #expect(afterFileRank < afterSpotlightRank)
        #expect(afterBoost.matches[afterSpotlightRank].frecencyScore <= 60.0)
    }

    @Test("H6 live catalog: security beats competing SECURITY.md and security_policy.pdf with vectors enabled")
    func liveCatalogSecurityBeatsCompetingFiles() async throws {
        let liveCatalog = MacOSSystemSettingsCatalog(isPortableMac: true, preferredLanguages: ["en"])
        let items = [
            IndexedItem(
                path: "/Users/test/Code/repo/SECURITY.md",
                name: "SECURITY.md",
                kind: .file
            ),
            IndexedItem(
                path: "/Users/test/Documents/security_policy.pdf",
                name: "security_policy.pdf",
                kind: .file
            ),
        ]
        let engine = try Self.makeEngine(items: items, enableVectorSearch: true, catalog: liveCatalog)

        let response = await engine.search("security", limit: 15)
        let top = try #require(response.matches.first)
        #expect(top.matchSource == .systemSetting)
        #expect(top.item.name == "Privacy & Security")
        #expect(top.score >= 1000.0)
        let securityMD = try #require(response.matches.first { $0.item.name == "SECURITY.md" })
        #expect(top.score > securityMD.score)
        let policyPDF = try #require(response.matches.first { $0.item.name == "security_policy.pdf" })
        #expect(top.score > policyPDF.score)
    }

    @Test("H6 live catalog: dark, bluetooth, and cal rank the right primary destination #1")
    func liveCatalogCoreQueriesRankCorrectly() async throws {
        let liveCatalog = MacOSSystemSettingsCatalog(isPortableMac: true, preferredLanguages: ["en"])
        let items = [
            IndexedItem(
                path: "/System/Applications/Utilities/Bluetooth File Exchange.app",
                name: "Bluetooth File Exchange.app",
                kind: .application
            ),
            IndexedItem(
                path: "/System/Applications/Calculator.app",
                name: "Calculator.app",
                kind: .application
            ),
            IndexedItem(
                path: "/System/Applications/Calendar.app",
                name: "Calendar.app",
                kind: .application
            ),
        ]
        let engine = try Self.makeEngine(items: items, enableVectorSearch: true, catalog: liveCatalog)

        let darkTop = try #require((await engine.search("dark", limit: 10)).matches.first)
        #expect(darkTop.matchSource == .systemSetting)
        #expect(darkTop.item.name == "Appearance")

        let bluetoothTop = try #require((await engine.search("bluetooth", limit: 10)).matches.first)
        #expect(bluetoothTop.matchSource == .systemSetting)
        #expect(bluetoothTop.item.name == "Bluetooth")

        let calMatches = (await engine.search("cal", limit: 10)).matches
        let calTop = try #require(calMatches.first)
        #expect(calTop.item.name == "Calculator.app" || calTop.item.name == "Calendar.app")
        #expect(!calMatches.contains { $0.matchSource == .systemSetting })

        // Verify 3-char "mic" and "cam" do not surface incidental index-bag matches.
        let micMatches = (await engine.search("mic", limit: 10)).matches
        #expect(!micMatches.contains { $0.item.name == "Siri" })
        let camMatches = (await engine.search("cam", limit: 10)).matches
        #expect(!camMatches.contains { $0.item.name == "Classroom" })
    }

    @Test("M4 live catalog: sub-pane destinations resolve to exact Privacy anchors")
    func liveCatalogFullDiskAccessDeepLink() async throws {
        let liveCatalog = MacOSSystemSettingsCatalog(isPortableMac: true, preferredLanguages: ["en"])
        let engine = try Self.makeEngine(enableVectorSearch: true, catalog: liveCatalog)

        let fdaTop = try #require((await engine.search("full disk access", limit: 10)).matches.first)
        #expect(fdaTop.matchSource == .systemSetting)
        #expect(fdaTop.item.name == "Privacy & Security")
        #expect(fdaTop.snippet == "Full Disk Access")
        #expect(fdaTop.actionURL == "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
        #expect(fdaTop.id == "setting:com.apple.settings.PrivacySecurity.extension:Privacy_AllFiles")

        let screenRecTop = try #require((await engine.search("settings:privacy screen recording", limit: 10)).matches.first)
        #expect(screenRecTop.item.name == "Privacy & Security")
        #expect(screenRecTop.actionURL == "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        #expect(screenRecTop.id == "setting:com.apple.settings.PrivacySecurity.extension:Privacy_ScreenCapture")

        let locSvcTop = try #require((await engine.search("settings:privacy location services", limit: 10)).matches.first)
        #expect(locSvcTop.item.name == "Privacy & Security")
        #expect(locSvcTop.actionURL == "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices")
        #expect(locSvcTop.id == "setting:com.apple.settings.PrivacySecurity.extension:Privacy_LocationServices")
    }

    @Test("M5: sub-pane selection history is isolated by match.id and parses array legacyBundleIdentifier")
    func subPaneFrecencyIsScopedToSubPane() async throws {
        let liveCatalog = MacOSSystemSettingsCatalog(isPortableMac: true, preferredLanguages: ["en"])
        let panes = liveCatalog.loadPanes()
        let batteryPane = try #require(panes.first { $0.bundleID == "com.apple.Battery-Settings.extension" })
        #expect(batteryPane.legacyBundleID == "com.apple.preference.battery")

        let engine = try Self.makeEngine(catalog: liveCatalog)

        let fda = try #require((await engine.search("full disk access", limit: 5)).matches.first)
        #expect(fda.actionURL == "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")

        engine.recordSelection(query: "full disk access", match: fda)

        let timeZone = try #require((await engine.search("time zone", limit: 5)).matches.first)
        #expect(timeZone.item.name == "Date & Time")

        let privacy = try #require((await engine.search("privacy", limit: 5)).matches.first)
        #expect(privacy.item.name == "Privacy & Security")
        #expect(privacy.id == "setting:com.apple.settings.PrivacySecurity.extension")
        #expect(privacy.frecencyScore == 0)

        // Selecting Battery Health must give 0 boost to Battery and Low Power Mode.
        let batteryHealth = try #require((await engine.search("battery health", limit: 5)).matches.first)
        #expect(batteryHealth.id == "setting:com.apple.Battery-Settings.extension:batteryhealth")
        engine.recordSelection(query: "battery health", match: batteryHealth)

        let batteryHealthAfter = try #require((await engine.search("battery health", limit: 5)).matches.first)
        #expect(batteryHealthAfter.frecencyScore > 0)

        let batteryAfter = try #require((await engine.search("battery", limit: 5)).matches.first)
        #expect(batteryAfter.id == "setting:com.apple.Battery-Settings.extension")
        #expect(batteryAfter.frecencyScore == 0)

        let lowPowerAfter = try #require((await engine.search("low power mode", limit: 5)).matches.first)
        #expect(lowPowerAfter.id == "setting:com.apple.Battery-Settings.extension:currentSource")
        #expect(lowPowerAfter.frecencyScore == 0)
    }

    @Test("M6 live catalog: short technical aliases and compound Settings queries resolve accurately with no path leaks")
    func liveCatalogCompoundQueriesAndNoPathLeaks() async throws {
        let liveCatalog = MacOSSystemSettingsCatalog(isPortableMac: true, preferredLanguages: ["en"])
        let engine = try Self.makeEngine(catalog: liveCatalog)

        let dnsTop = try #require((await engine.search("settings:dns", limit: 10)).matches.first)
        #expect(dnsTop.item.name == "Network")

        let ipTop = try #require((await engine.search("settings:ip", limit: 10)).matches.first)
        #expect(ipTop.item.name == "Network")

        let tzTop = try #require((await engine.search("settings:timezone", limit: 10)).matches.first)
        #expect(tzTop.item.name == "Date & Time")
        #expect(tzTop.actionURL == "x-apple.systempreferences:com.apple.preference.datetime?TimeZonePref")

        let permTop = try #require((await engine.search("settings:permissions", limit: 10)).matches.first)
        #expect(permTop.item.name == "Privacy & Security")

        let privacyCam = await engine.search("settings:privacy camera", limit: 10)
        let privacyCamTop = try #require(privacyCam.matches.first)
        #expect(privacyCamTop.item.name == "Privacy & Security")
        #expect(privacyCamTop.actionURL == "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")

        let networkDNS = await engine.search("settings:network dns", limit: 10)
        let networkDNSTop = try #require(networkDNS.matches.first)
        #expect(networkDNSTop.item.name == "Network")
        #expect(networkDNSTop.actionURL == "x-apple.systempreferences:com.apple.preference.network?DNS")

        let extSound = await engine.search("settings:extensionkit sound", limit: 10)
        #expect(extSound.matches.isEmpty)

        let libSound = await engine.search("settings:library sound", limit: 10)
        #expect(libSound.matches.isEmpty)
    }

    @Test("M7 live catalog: German preferredLanguages resolves localized searchTerms and display name")
    func liveCatalogGermanLocalization() async throws {
        let germanCatalog = MacOSSystemSettingsCatalog(isPortableMac: true, preferredLanguages: ["de"])
        let engine = try Self.makeEngine(catalog: germanCatalog)

        let match = try #require((await engine.search("Vollzugriff auf die Festplatte", limit: 10)).matches.first)
        #expect(match.matchSource == .systemSetting)
        #expect(match.item.name == "Datenschutz & Sicherheit")
        #expect(match.actionURL == "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
        #expect(match.id == "setting:com.apple.settings.PrivacySecurity.extension:Privacy_AllFiles")
    }

    @Test("M7 live catalog: isPortableMac filters entry-level and group-level desktopOnly/portableOnly entries")
    func liveCatalogHardwareFiltering() async throws {
        let portableCatalog = MacOSSystemSettingsCatalog(isPortableMac: true, preferredLanguages: ["en"])
        let desktopCatalog = MacOSSystemSettingsCatalog(isPortableMac: false, preferredLanguages: ["en"])

        let portablePanes = portableCatalog.loadPanes()
        let desktopPanes = desktopCatalog.loadPanes()

        let portableBattery = try #require(portablePanes.first { $0.bundleID == "com.apple.Battery-Settings.extension" })
        let desktopBattery = try #require(desktopPanes.first { $0.bundleID == "com.apple.Battery-Settings.extension" })
        #expect(!portableBattery.subPanes.contains { $0.isDesktopOnly })
        #expect(desktopBattery.subPanes.contains { $0.isDesktopOnly })

        let portableCC = try #require(portablePanes.first { $0.bundleID == "com.apple.ControlCenter-Settings.extension" })
        let desktopCC = try #require(desktopPanes.first { $0.bundleID == "com.apple.ControlCenter-Settings.extension" })
        #expect(portableCC.subPanes.contains { $0.isPortableOnly })
        #expect(!desktopCC.subPanes.contains { $0.isPortableOnly })

        // Group-level portableOnly inheritance on Trackpad's trackpadTab group.
        let portableTrackpad = try #require(portablePanes.first { $0.bundleID == "com.apple.Trackpad-Settings.extension" })
        let desktopTrackpad = try #require(desktopPanes.first { $0.bundleID == "com.apple.Trackpad-Settings.extension" })
        #expect(portableTrackpad.subPanes.contains { $0.groupID == "trackpadTab" })
        #expect(!desktopTrackpad.subPanes.contains { $0.groupID == "trackpadTab" })
        #expect(portableTrackpad.subPanes.contains { $0.title.localizedCaseInsensitiveContains("force click") })
        #expect(!desktopTrackpad.subPanes.contains { $0.title.localizedCaseInsensitiveContains("force click") })

        let portableEngine = try Self.makeEngine(catalog: portableCatalog)
        let desktopEngine = try Self.makeEngine(catalog: desktopCatalog)
        let portableUPS = await portableEngine.search("settings:ups", limit: 10)
        let desktopUPS = await desktopEngine.search("settings:ups", limit: 10)
        #expect(!portableUPS.matches.contains { $0.item.name == "Battery" })
        #expect(desktopUPS.matches.contains { $0.item.name == "Battery" })

        let portableForce = await portableEngine.search("settings:force click", limit: 10)
        let desktopForce = await desktopEngine.search("settings:force click", limit: 10)
        #expect(portableForce.matches.contains { $0.item.name == "Trackpad" })
        #expect(!desktopForce.matches.contains { $0.item.name == "Trackpad" })
    }

    @Test("Low: single-source SearchEngine path deduplicates duplicate content matches while preserving order")
    func singleSourceDeduplicatesPreservingOrder() async throws {
        struct DuplicateContentSource: SearchSource {
            let sourceID = "dup-content"
            func search(query: ParsedQuery, limit: Int) async -> [SearchMatch] {
                let item = IndexedItem(id: 1, path: "/Users/test/notes.md", name: "notes.md", kind: .file)
                return [
                    SearchMatch(
                        id: "dup-1",
                        item: item,
                        score: 10,
                        lexicalScore: 10,
                        snippet: "same snippet",
                        matchSource: .fileContent
                    ),
                    SearchMatch(
                        id: "dup-2",
                        item: item,
                        score: 20,
                        lexicalScore: 20,
                        snippet: "same snippet",
                        matchSource: .fileContent
                    ),
                ]
            }
        }

        let engine = try Self.makeEngine(enableSystemSettings: false)
        engine.registerSource(DuplicateContentSource())
        let response = await engine.search("notes", limit: 10)
        #expect(response.matches.count == 1)
        #expect(response.matches.first?.score == 20)
    }

    // MARK: - Static catalog unit tests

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

    @Test("L1: date and time matches Date & Time with non-empty valid highlight ranges")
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
        #expect(!top.matchedRanges.isEmpty)
        for range in top.matchedRanges {
            #expect(range.lowerBound >= 0 && range.upperBound <= top.item.name.count && range.lowerBound < range.upperBound)
        }
    }

    @Test("privacy and full disk access rank Privacy & Security first with snippet and deep-link")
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
        #expect(fdaTop.actionURL == "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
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

    @Test("Exact short acronyms dns and vpn match Network settings in static catalog")
    func exactShortAcronymKeywordMatches() async throws {
        let engine = try Self.makeEngine()

        for query in ["dns", "vpn"] {
            let top = try #require((await engine.search(query, limit: 10)).matches.first)
            #expect(top.matchSource == .systemSetting)
            #expect(top.item.name == "Network")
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

    @Test("Night Shift keyword surfaces Displays pane with snippet and anchor URL")
    func nightShiftSurfacesDisplays() async throws {
        let engine = try Self.makeEngine()
        let top = try #require((await engine.search("night shift", limit: 10)).matches.first)
        #expect(top.matchSource == .systemSetting)
        #expect(top.item.name == "Displays")
        #expect(top.snippet == "Night Shift")
        #expect(top.actionURL == "x-apple.systempreferences:com.apple.preference.displays?nightShiftSection")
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
    func searchConfigDefaults() throws {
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
        let engine = try SearchEngine(config: isolated)
        #expect(engine.systemSettingsSource == nil)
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

        for pane in panes {
            #expect(!pane.displayName.contains("\u{2011}"))
            #expect(!pane.displayName.contains("\u{00A0}"))
            #expect(pane.settingsURL == "x-apple.systempreferences:\(pane.bundleID)")
        }
    }
}
