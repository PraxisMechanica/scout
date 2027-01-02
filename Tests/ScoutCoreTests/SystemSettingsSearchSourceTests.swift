import Foundation
import Testing
@testable import ScoutCore

@Suite("System Settings Panes Search & Ranking")
struct SystemSettingsSearchSourceTests {
    private static let liveCatalog = MacOSSystemSettingsCatalog(isPortableMac: true, preferredLanguages: ["en"])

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
        let engine = try SearchEngine(config: config, systemSettingsCatalog: catalog)
        if !items.isEmpty {
            try engine.indexItemsImmediately(items, embedSynchronously: enableVectorSearch)
        }
        return engine
    }

    private static func top(_ engine: SearchEngine, _ query: String, limit: Int = 10) async throws -> SearchMatch {
        try #require((await engine.search(query, limit: limit)).matches.first)
    }

    // MARK: - H5: Empty-query and multi-source tie-break ordering

    @Test("H5: empty query returns nothing and app: with enableSystemSettings preserves app-first ordering")
    func emptyQueryPreservesAppFirstOrdering() async throws {
        let items = [
            IndexedItem(path: "/Users/test/Documents/174", kind: .file, modifiedAt: 100),
            IndexedItem(path: "/Users/test/Documents/17431", kind: .file, modifiedAt: 100),
            IndexedItem(path: "/Users/test/Code/auth_minimax.py", kind: .file, modifiedAt: 100),
            IndexedItem(path: "/Users/test/Code/kubernetes_deploy.yaml", kind: .file, modifiedAt: 100),
            IndexedItem(path: "/Users/test/Docs/Q4_Budget_2025.xlsx", kind: .file, modifiedAt: 100),
            IndexedItem(path: "/Users/test/Code/src", kind: .folder, modifiedAt: 100),
            IndexedItem(path: "/System/Applications/Utilities/Bluetooth File Exchange.app", kind: .application, modifiedAt: 50),
        ]
        let disabledEngine = try Self.makeEngine(items: items, enableSystemSettings: false)
        let enabledEngine = try Self.makeEngine(items: items, enableSystemSettings: true)

        #expect((await disabledEngine.search("", limit: 10)).matches.isEmpty)
        #expect((await enabledEngine.search("", limit: 10)).matches.isEmpty)
        #expect((await disabledEngine.search("   ", limit: 10)).matches.isEmpty)
        #expect((await enabledEngine.search("   ", limit: 10)).matches.isEmpty)

        let disabledOrder = (await disabledEngine.search("app:", limit: 10)).matches.map(\.item.name)
        let enabledOrder = (await enabledEngine.search("app:", limit: 10)).matches.map(\.item.name)

        #expect(enabledOrder.first == "Bluetooth File Exchange.app")
        #expect(enabledOrder == disabledOrder)
    }

    @Test("H5: HybridRanker.merge preserves kind==application and modifiedAt desc tie-breakers")
    func hybridRankerMergePreservesTieBreakers() {
        let olderShort = SearchMatch(
            id: "/Users/test/z.pdf",
            item: IndexedItem(id: 1, path: "/Users/test/z.pdf", kind: .file, modifiedAt: 100),
            score: 500, lexicalScore: 500, matchSource: .filename
        )
        let newerLong = SearchMatch(
            id: "/Users/test/review-of-accounts.pdf",
            item: IndexedItem(id: 2, path: "/Users/test/review-of-accounts.pdf", kind: .file, modifiedAt: 900),
            score: 500, lexicalScore: 500, matchSource: .filename
        )
        let appSameScore = SearchMatch(
            id: "/Applications/AlphaLauncher.app",
            item: IndexedItem(id: 3, path: "/Applications/AlphaLauncher.app", kind: .application, modifiedAt: 50),
            score: 500, lexicalScore: 500, matchSource: .application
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
        let items = [IndexedItem(path: "/Users/test/Documents/privacy-and-operational-controls.md", kind: .file)]
        let engine = try Self.makeEngine(items: items, enableVectorSearch: true, catalog: Self.liveCatalog)

        let response = await engine.search("privacy", limit: 30)
        let names = response.matches.map(\.item.name)
        #expect(names.count >= 5)
        #expect(names[0] == "Privacy & Security")
        #expect(response.matches[0].matchSource == .systemSetting)
        #expect(names[1] == "privacy-and-operational-controls.md")
        #expect(response.matches[1].matchSource == .filename)

        let fileRank = try #require(names.firstIndex(of: "privacy-and-operational-controls.md"))
        let requiredIncidentals = ["Spotlight", "Screen Time"]
        for incidental in requiredIncidentals {
            let incidentalRank = try #require(names.firstIndex(of: incidental))
            #expect(fileRank < incidentalRank)
            #expect(response.matches[incidentalRank].score <= 440.0)
        }
        let incidentalSettings = response.matches.enumerated().filter { offset, match in
            offset > 0 && match.item.kind == .systemSetting
        }
        #expect(!incidentalSettings.isEmpty)
        for (incidentalRank, match) in incidentalSettings {
            #expect(fileRank < incidentalRank)
            #expect(match.score <= 440.0)
        }

        // Record 7 selections of Spotlight and 8 selections of Screen Time for "privacy"
        // (matching the actual query prefix so removing the incidental cap immediately breaks rank/cap assertions).
        let spotlightPrivacy = try #require(response.matches.first { $0.item.name == "Spotlight" })
        for _ in 0..<7 {
            engine.recordSelection(query: "privacy", match: spotlightPrivacy)
        }
        let screenTimePrivacy = try #require(response.matches.first { $0.item.name == "Screen Time" })
        for _ in 0..<8 {
            engine.recordSelection(query: "privacy", match: screenTimePrivacy)
        }

        let afterBoost = await engine.search("privacy", limit: 30)
        let afterNames = afterBoost.matches.map(\.item.name)
        #expect(afterNames[0] == "Privacy & Security")
        let afterFileRank = try #require(afterNames.firstIndex(of: "privacy-and-operational-controls.md"))
        let afterSpotlightRank = try #require(afterNames.firstIndex(of: "Spotlight"))
        let afterScreenTimeRank = try #require(afterNames.firstIndex(of: "Screen Time"))
        #expect(afterFileRank < afterSpotlightRank)
        #expect(afterFileRank < afterScreenTimeRank)
        #expect(afterBoost.matches[afterSpotlightRank].frecencyScore > 0)
        #expect(afterBoost.matches[afterSpotlightRank].frecencyScore <= 60.0)
        #expect(afterBoost.matches[afterScreenTimeRank].frecencyScore > 0)
        #expect(afterBoost.matches[afterScreenTimeRank].frecencyScore <= 60.0)
        #expect(afterBoost.matches[afterScreenTimeRank].score < afterBoost.matches[afterFileRank].score)
        #expect(afterBoost.matches[afterSpotlightRank].score < afterBoost.matches[afterFileRank].score)
        for (incidentalRank, match) in afterBoost.matches.enumerated()
        where incidentalRank > 0 && match.item.kind == .systemSetting {
            #expect(afterFileRank < incidentalRank)
            #expect(match.score < afterBoost.matches[afterFileRank].score)
            #expect(match.frecencyScore <= 60.0)
        }

        // Record 4 selections of Privacy & Security (System Services incidental multi-token match)
        // for "time zone" and confirm Date & Time exact sub-pane title stays #1.
        let tzBefore = await engine.search("time zone", limit: 15)
        #expect(tzBefore.matches.first?.item.name == "Date & Time")
        let systemServices = try #require(tzBefore.matches.first {
            $0.id == "setting:com.apple.settings.PrivacySecurity.extension:Privacy_SystemServices"
        })
        for _ in 0..<4 {
            engine.recordSelection(query: "time zone", match: systemServices)
        }

        let tzAfter = await engine.search("time zone", limit: 15)
        #expect(tzAfter.matches.first?.item.name == "Date & Time")
        let sysAfter = try #require(tzAfter.matches.first {
            $0.id == "setting:com.apple.settings.PrivacySecurity.extension:Privacy_SystemServices"
        })
        #expect(sysAfter.frecencyScore > 0)
        #expect(sysAfter.frecencyScore <= 60.0)
        #expect(sysAfter.score < tzAfter.matches[0].score)
    }

    @Test("H6 live catalog: security beats competing SECURITY.md and security_policy.pdf with vectors enabled")
    func liveCatalogSecurityBeatsCompetingFiles() async throws {
        let items = [
            IndexedItem(path: "/Users/test/Code/repo/SECURITY.md", kind: .file),
            IndexedItem(path: "/Users/test/Documents/security_policy.pdf", kind: .file),
        ]
        let engine = try Self.makeEngine(items: items, enableVectorSearch: true, catalog: Self.liveCatalog)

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
        let items = [
            IndexedItem(path: "/System/Applications/Utilities/Bluetooth File Exchange.app", kind: .application),
            IndexedItem(path: "/System/Applications/Calculator.app", kind: .application),
            IndexedItem(path: "/System/Applications/Calendar.app", kind: .application),
            IndexedItem(path: "/Applications/Microsoft Word.app", kind: .application),
            IndexedItem(path: "/Users/test/Documents/mic_notes.txt", kind: .file),
            IndexedItem(path: "/Applications/CameraApp.app", kind: .application),
        ]
        let engine = try Self.makeEngine(items: items, enableVectorSearch: true, catalog: Self.liveCatalog)

        let darkTop = try await Self.top(engine, "dark")
        #expect(darkTop.matchSource == .systemSetting)
        #expect(darkTop.item.name == "Appearance")

        let bluetoothTop = try await Self.top(engine, "bluetooth")
        #expect(bluetoothTop.matchSource == .systemSetting)
        #expect(bluetoothTop.item.name == "Bluetooth")

        let calMatches = (await engine.search("cal", limit: 10)).matches
        let calTop = try #require(calMatches.first)
        #expect(calTop.item.name == "Calculator.app" || calTop.item.name == "Calendar.app")
        #expect(!calMatches.contains { $0.matchSource == .systemSetting })

        // Verify 3-char "mic" and "cam" return positive app/file controls and do not surface
        // incidental System Settings index-bag matches.
        let micMatches = (await engine.search("mic", limit: 50)).matches
        #expect(micMatches.contains { $0.item.name == "Microsoft Word.app" })
        #expect(micMatches.contains { $0.item.name == "mic_notes.txt" })
        #expect(micMatches.filter { $0.matchSource == .systemSetting }.isEmpty)
        let camMatches = (await engine.search("cam", limit: 50)).matches
        #expect(camMatches.first?.item.name == "CameraApp.app")
        #expect(camMatches.filter { $0.matchSource == .systemSetting }.isEmpty)
        let micSettingsOnly = (await engine.search("settings:mic", limit: 50)).matches
        #expect(!micSettingsOnly.contains { $0.item.name == "Siri" })
        let camSettingsOnly = (await engine.search("settings:cam", limit: 50)).matches
        #expect(!camSettingsOnly.contains { $0.item.name == "Classroom" })
        // Verify full queries still resolve to the right Settings panes.
        #expect((try await Self.top(engine, "settings:microphone")).matchSource == .systemSetting)
        let cameraTop = try await Self.top(engine, "settings:camera")
        #expect(cameraTop.item.name == "Privacy & Security")
        #expect(cameraTop.actionURL == "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")
    }

    @Test("M4 live catalog: sub-pane destinations resolve to exact Privacy anchors")
    func liveCatalogFullDiskAccessDeepLink() async throws {
        let engine = try Self.makeEngine(enableVectorSearch: true, catalog: Self.liveCatalog)

        let fdaTop = try await Self.top(engine, "full disk access")
        #expect(fdaTop.matchSource == .systemSetting)
        #expect(fdaTop.item.name == "Privacy & Security")
        #expect(fdaTop.snippet == "Full Disk Access")
        #expect(fdaTop.actionURL == "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
        #expect(fdaTop.id == "setting:com.apple.settings.PrivacySecurity.extension:Privacy_AllFiles")

        let screenRecTop = try await Self.top(engine, "settings:privacy screen recording")
        #expect(screenRecTop.item.name == "Privacy & Security")
        #expect(screenRecTop.actionURL == "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        #expect(screenRecTop.id == "setting:com.apple.settings.PrivacySecurity.extension:Privacy_ScreenCapture")

        let locSvcTop = try await Self.top(engine, "settings:privacy location services")
        #expect(locSvcTop.item.name == "Privacy & Security")
        #expect(locSvcTop.actionURL == "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices")
        #expect(locSvcTop.id == "setting:com.apple.settings.PrivacySecurity.extension:Privacy_LocationServices")

        // Verify equal-score alias tie-breaking picks Privacy_ScreenCapture over Privacy_RemoteDesktop.
        let screenCapTop = try await Self.top(engine, "settings:screen capture")
        #expect(screenCapTop.item.name == "Privacy & Security")
        #expect(screenCapTop.snippet == "Screen Recording")
        #expect(screenCapTop.actionURL == "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        #expect(screenCapTop.id == "setting:com.apple.settings.PrivacySecurity.extension:Privacy_ScreenCapture")

        let privacyScreenCapTop = try await Self.top(engine, "settings:privacy screen capture")
        #expect(privacyScreenCapTop.actionURL == "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        #expect(privacyScreenCapTop.id == "setting:com.apple.settings.PrivacySecurity.extension:Privacy_ScreenCapture")

        // Confirm the native English Privacy_AllFiles .searchTerms entry is loaded alongside the curated alias.
        let privacyPane = try #require(Self.liveCatalog.loadPanes().first {
            $0.bundleID == "com.apple.settings.PrivacySecurity.extension"
        })
        let hasNativeFDA = privacyPane.subPanes.contains { sub in
            sub.groupID == "Privacy_AllFiles"
                && !sub.isCurated
                && sub.indexTerms.contains { $0.localizedCaseInsensitiveContains("full disk access") }
        }
        #expect(hasNativeFDA)
    }

    @Test("M5: sub-pane selection history is isolated by match.id and parses array legacyBundleIdentifier")
    func subPaneFrecencyIsScopedToSubPane() async throws {
        let panes = Self.liveCatalog.loadPanes()
        let batteryPane = try #require(panes.first { $0.bundleID == "com.apple.Battery-Settings.extension" })
        #expect(batteryPane.legacyBundleID == "com.apple.preference.battery")

        let engine = try Self.makeEngine(catalog: Self.liveCatalog)

        let fda = try await Self.top(engine, "full disk access", limit: 5)
        #expect(fda.actionURL == "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
        engine.recordSelection(query: "full disk access", match: fda)

        let fdaAfter = try await Self.top(engine, "full disk access", limit: 5)
        #expect(fdaAfter.id == fda.id)
        #expect(fdaAfter.frecencyScore > 0)
        #expect((try await Self.top(engine, "time zone", limit: 5)).item.name == "Date & Time")

        let privacy = try await Self.top(engine, "privacy", limit: 5)
        #expect(privacy.item.name == "Privacy & Security")
        #expect(privacy.id == "setting:com.apple.settings.PrivacySecurity.extension")
        #expect(privacy.frecencyScore == 0)

        // Selecting Battery Health must give 0 boost to Battery and Low Power Mode.
        let batteryHealth = try await Self.top(engine, "battery health", limit: 5)
        #expect(batteryHealth.id == "setting:com.apple.Battery-Settings.extension:batteryhealth")
        engine.recordSelection(query: "battery health", match: batteryHealth)
        #expect((try await Self.top(engine, "battery health", limit: 5)).frecencyScore > 0)

        let batteryAfter = try await Self.top(engine, "battery", limit: 5)
        #expect(batteryAfter.id == "setting:com.apple.Battery-Settings.extension")
        #expect(batteryAfter.frecencyScore == 0)

        let lowPowerAfter = try await Self.top(engine, "low power mode", limit: 5)
        #expect(lowPowerAfter.id == "setting:com.apple.Battery-Settings.extension:currentSource")
        #expect(lowPowerAfter.frecencyScore == 0)

        // Directly prove isolation when two distinct sub-panes share the exact same fallback actionURL.
        let sharedURL = "x-apple.systempreferences:com.example.SharedPane"
        let sharedCatalog = StaticSystemSettingsCatalog(panes: [
            SystemSettingPane(
                bundleID: "com.example.SharedPane",
                displayName: "Shared Pane",
                bundlePath: "/System/Library/ExtensionKit/Extensions/SharedPane.appex",
                settingsURL: sharedURL,
                subPanes: [
                    SystemSettingSubPane(groupID: "alphaGroup", title: "Alpha Option", anchorURL: sharedURL),
                    SystemSettingSubPane(groupID: "betaGroup", title: "Beta Option", anchorURL: sharedURL),
                ]
            ),
        ])
        let sharedEngine = try Self.makeEngine(catalog: sharedCatalog)
        let alpha = try await Self.top(sharedEngine, "alpha option", limit: 5)
        let beta = try await Self.top(sharedEngine, "beta option", limit: 5)
        #expect(alpha.actionURL == sharedURL)
        #expect(beta.actionURL == sharedURL)
        #expect(alpha.id != beta.id)
        sharedEngine.recordSelection(query: "alpha option", match: alpha)
        #expect((try await Self.top(sharedEngine, "alpha option", limit: 5)).frecencyScore > 0)
        #expect((try await Self.top(sharedEngine, "beta option", limit: 5)).frecencyScore == 0)
    }

    @Test("M6 live catalog: short technical aliases and compound Settings queries resolve accurately with no path leaks")
    func liveCatalogCompoundQueriesAndNoPathLeaks() async throws {
        let engine = try Self.makeEngine(catalog: Self.liveCatalog)

        #expect((try await Self.top(engine, "settings:dns")).item.name == "Network")
        #expect((try await Self.top(engine, "settings:ip")).item.name == "Network")

        let tzTop = try await Self.top(engine, "settings:timezone")
        #expect(tzTop.item.name == "Date & Time")
        #expect(tzTop.actionURL == "x-apple.systempreferences:com.apple.preference.datetime?TimeZonePref")
        #expect((try await Self.top(engine, "settings:permissions")).item.name == "Privacy & Security")
        #expect((try await Self.top(engine, "settings:airpods")).item.name == "Bluetooth")

        let updatesTop = try await Self.top(engine, "settings:updates")
        #expect(updatesTop.item.name == "Software Update")
        #expect(updatesTop.id == "setting:com.apple.Software-Update-Settings.extension")
        let updatesURL = try #require(updatesTop.actionURL)
        #expect(updatesURL.contains("Software-Update") || updatesURL.contains("com.apple.preferences.softwareupdate"))

        let energyTop = try await Self.top(engine, "settings:energy")
        #expect(energyTop.matchSource == .systemSetting)
        #expect(energyTop.id == "setting:com.apple.Battery-Settings.extension")
        #expect(energyTop.actionURL?.contains("com.apple.Battery-Settings.extension") == true)
        #expect(energyTop.item.name == "Battery")
        #expect(energyTop.item.name != "About")

        let energySaverTop = try await Self.top(engine, "settings:energy saver")
        #expect(energySaverTop.id == "setting:com.apple.Battery-Settings.extension")
        #expect(energySaverTop.item.name != "About")

        let desktopEngine = try Self.makeEngine(
            catalog: MacOSSystemSettingsCatalog(isPortableMac: false, preferredLanguages: ["en"])
        )
        let desktopEnergyTop = try await Self.top(desktopEngine, "settings:energy")
        #expect(desktopEnergyTop.matchSource == .systemSetting)
        #expect(desktopEnergyTop.id == "setting:com.apple.Battery-Settings.extension")
        #expect(desktopEnergyTop.actionURL?.contains("com.apple.Battery-Settings.extension") == true)
        #expect(desktopEnergyTop.item.name != "About")

        let cameraTop = try await Self.top(engine, "settings:camera")
        #expect(cameraTop.item.name == "Privacy & Security")
        #expect(cameraTop.actionURL == "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")
        #expect(cameraTop.id == "setting:com.apple.settings.PrivacySecurity.extension:Privacy_Camera")

        let privacyCamTop = try await Self.top(engine, "settings:privacy camera")
        #expect(privacyCamTop.item.name == "Privacy & Security")
        #expect(privacyCamTop.actionURL == "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")

        let networkDNSTop = try await Self.top(engine, "settings:network dns")
        #expect(networkDNSTop.item.name == "Network")
        #expect(networkDNSTop.actionURL == "x-apple.systempreferences:com.apple.preference.network?DNS")

        #expect((await engine.search("settings:extensionkit sound", limit: 10)).matches.isEmpty)
        #expect((await engine.search("settings:library sound", limit: 10)).matches.isEmpty)
    }

    @Test("M7 live catalog: German preferredLanguages resolves localized searchTerms and display names")
    func liveCatalogGermanLocalization() async throws {
        let germanPortableCatalog = MacOSSystemSettingsCatalog(isPortableMac: true, preferredLanguages: ["de"])
        let germanDesktopCatalog = MacOSSystemSettingsCatalog(isPortableMac: false, preferredLanguages: ["de"])
        let engine = try Self.makeEngine(catalog: germanPortableCatalog)

        let match = try #require((await engine.search("Vollzugriff auf die Festplatte", limit: 10)).matches.first)
        #expect(match.matchSource == .systemSetting)
        #expect(match.item.name == "Datenschutz & Sicherheit")
        #expect(match.actionURL == "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
        #expect(match.id == "setting:com.apple.settings.PrivacySecurity.extension:Privacy_AllFiles")

        let batterieTop = try #require((await engine.search("Batterie", limit: 10)).matches.first)
        #expect(batterieTop.item.name == "Batterie")
        #expect(batterieTop.item.name != "PowerPreferences")

        let batteriezustandTop = try #require((await engine.search("Batteriezustand", limit: 10)).matches.first)
        #expect(batteriezustandTop.item.name == "Batterie")
        #expect(batteriezustandTop.item.name != "PowerPreferences")

        let desktopBattery = try #require(germanDesktopCatalog.loadPanes().first {
            $0.bundleID == "com.apple.Battery-Settings.extension"
        })
        #expect(desktopBattery.displayName == "Energie")
        #expect(desktopBattery.displayName != "PowerPreferences")
    }

    @Test("M7 live catalog: isPortableMac filters entry-level and group-level desktopOnly/portableOnly entries")
    func liveCatalogHardwareFiltering() async throws {
        let desktopCatalog = MacOSSystemSettingsCatalog(isPortableMac: false, preferredLanguages: ["en"])
        let portablePanes = Self.liveCatalog.loadPanes()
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

        let portableEngine = try Self.makeEngine(catalog: Self.liveCatalog)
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

    @Test("Low: deduplicatePreservingOrder collapses duplicate Spotlight file matches keeping highest score")
    func spotlightDeduplicationCollapsesDuplicates() {
        let path = "/Users/test/Documents/report.pdf"
        let item = IndexedItem(id: 42, path: path, name: "report.pdf", kind: .file)
        let other = IndexedItem(id: 43, path: "/Users/test/Documents/other.pdf", name: "other.pdf", kind: .file)
        let matches = [
            SearchMatch(id: path, item: item, score: 50, lexicalScore: 50, matchSource: .filename),
            SearchMatch(id: other.path, item: other, score: 40, lexicalScore: 40, matchSource: .filename),
            SearchMatch(id: path, item: item, score: 80, lexicalScore: 80, matchSource: .filename),
        ]

        let deduped = HybridRanker.deduplicatePreservingOrder(matches, limit: 25)
        #expect(deduped.count == 2)
        #expect(deduped[0].item.path == path)
        #expect(deduped[0].score == 80)
        #expect(deduped[1].item.path == other.path)
    }

    // MARK: - Static catalog unit tests

    @Test("Bluetooth System Setting decisively beats Bluetooth File Exchange.app and files")
    func bluetoothRanksFirst() async throws {
        let items = [
            IndexedItem(path: "/System/Applications/Utilities/Bluetooth File Exchange.app", kind: .application),
            IndexedItem(path: "/Users/test/Documents/bluetooth.txt", kind: .file),
            IndexedItem(path: "/Users/test/Documents/Bluetooth", kind: .file),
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
            IndexedItem(path: "/System/Applications/Utilities/Bluetooth File Exchange.app", kind: .application),
            IndexedItem(path: "/Users/test/Documents/blue_notes.md", kind: .file),
        ]
        let engine = try Self.makeEngine(items: items)

        let top = try await Self.top(engine, "blu")
        #expect(top.matchSource == .systemSetting)
        #expect(top.item.name == "Bluetooth")
        #expect(top.snippet == nil)
    }

    @Test("L1: date and time matches Date & Time with non-empty valid highlight ranges")
    func dateAndTimeEquivalence() async throws {
        let engine = try Self.makeEngine(items: [IndexedItem(path: "/Users/test/Documents/date_notes.txt", kind: .file)])
        let top = try await Self.top(engine, "date and time")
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
        let engine = try Self.makeEngine(items: [IndexedItem(path: "/Users/test/Documents/privacy_policy.pdf", kind: .file)])

        let privacyTop = try await Self.top(engine, "privacy")
        #expect(privacyTop.matchSource == .systemSetting)
        #expect(privacyTop.item.name == "Privacy & Security")
        #expect(privacyTop.snippet == nil)

        let fdaTop = try await Self.top(engine, "full disk access")
        #expect(fdaTop.matchSource == .systemSetting)
        #expect(fdaTop.item.name == "Privacy & Security")
        #expect(fdaTop.snippet == "Full Disk Access")
        #expect(fdaTop.actionURL == "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
    }

    @Test("wifi and wi-fi rank Wi-Fi first including Unicode hyphen normalization")
    func wifiAndUnicodeHyphen() async throws {
        let engine = try Self.makeEngine(items: [IndexedItem(path: "/Users/test/Documents/wifi.txt", kind: .file)])

        for query in ["wifi", "wi-fi", "wi\u{2011}fi"] {
            let top = try await Self.top(engine, query)
            #expect(top.matchSource == .systemSetting)
            #expect(top.item.name == "Wi-Fi")
        }
    }

    @Test("Short query cal picks Calculator.app and does not falsely match Privacy & Security Calendars keyword")
    func shortQueryGuardProtectsCalculator() async throws {
        let engine = try Self.makeEngine(items: [IndexedItem(path: "/System/Applications/Calculator.app", kind: .application)])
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
            let top = try await Self.top(engine, query)
            #expect(top.matchSource == .systemSetting)
            #expect(top.item.name == "Network")
        }
    }

    @Test("Kind filter prefixes setting:, settings:, and pref: isolate System Settings; app: and file: exclude them")
    func kindFilterPrefixes() async throws {
        let items = [
            IndexedItem(path: "/System/Applications/Utilities/Bluetooth File Exchange.app", kind: .application),
            IndexedItem(path: "/Users/test/Documents/bluetooth_notes.txt", kind: .file),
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
        let panes = MacOSSystemSettingsCatalog(preferredLanguages: ["en"]).loadPanes()
        let byID = Dictionary(uniqueKeysWithValues: panes.map { ($0.bundleID, $0) })

        #expect(byID["com.apple.BluetoothSettings"]?.displayName == "Bluetooth")
        #expect(byID["com.apple.BluetoothSettings"]?.settingsURL == "x-apple.systempreferences:com.apple.BluetoothSettings")
        #expect(byID["com.apple.Date-Time-Settings.extension"]?.displayName == "Date & Time")
        #expect(byID["com.apple.settings.PrivacySecurity.extension"]?.displayName == "Privacy & Security")
        #expect(byID["com.apple.wifi-settings-extension"]?.displayName == "Wi-Fi")
        #expect(byID["com.apple.Battery-Settings.extension"]?.displayName == "Battery")
        #expect(byID["com.apple.Battery-Settings.extension"]?.legacyBundleID == "com.apple.preference.battery")
        #expect(byID["com.apple.Software-Update-Settings.extension"]?.displayName == "Software Update")
        #expect(byID["com.apple.Software-Update-Settings.extension"]?.settingsURL == "x-apple.systempreferences:com.apple.Software-Update-Settings.extension")
        #expect(byID["com.apple.Spotlight-Settings.extension"]?.legacyBundleID == "com.apple.preference.spotlight")
        #expect(byID["com.apple.Spotlight-Settings.extension"]?.subPanes.allSatisfy {
            !($0.anchorURL?.contains("com.apple.preference.speech") ?? false)
        } == true)
        #expect(byID["com.apple.FollowUpSettings.FollowUpSettingsExtension"] == nil)

        for pane in panes {
            #expect(!pane.displayName.contains("\u{2011}"))
            #expect(!pane.displayName.contains("\u{00A0}"))
            #expect(pane.settingsURL.hasPrefix("x-apple.systempreferences:"))
            #expect(!pane.settingsURL.hasSuffix(":"))
        }
    }

    @Test("Live catalog: exact and strong-prefix CoreServices apps outrank System Settings while exact Settings still win")
    func liveCatalogExactAndPrefixAppsVsSystemSettings() async throws {
        let items = [
            APFSCrawler.makeApplicationItem(
                path: "/System/Library/CoreServices/Finder.app/Contents/Applications/AirDrop.app",
                bundleName: "AirDrop.app",
                parentName: "Applications",
                modifiedAt: 100
            ),
            APFSCrawler.makeApplicationItem(
                path: "/System/Library/CoreServices/Applications/Keychain Access.app",
                bundleName: "Keychain Access.app",
                parentName: "Applications",
                modifiedAt: 100
            ),
            APFSCrawler.makeApplicationItem(
                path: "/System/Library/CoreServices/Finder.app",
                bundleName: "Finder.app",
                parentName: "CoreServices",
                modifiedAt: 100
            ),
            APFSCrawler.makeApplicationItem(
                path: "/System/Applications/Utilities/Bluetooth File Exchange.app",
                bundleName: "Bluetooth File Exchange.app",
                parentName: "Utilities",
                modifiedAt: 100
            ),
            APFSCrawler.makeApplicationItem(
                path: "/System/Applications/Calculator.app",
                bundleName: "Calculator.app",
                parentName: "Applications",
                modifiedAt: 100
            ),
            IndexedItem(path: "/Users/test/Code/repo/SECURITY.md", kind: .file),
        ]
        let engine = try Self.makeEngine(items: items, enableVectorSearch: true, catalog: Self.liveCatalog)

        let airDropSettingID = "setting:com.apple.AirDrop-Handoff-Settings.extension"

        let airdropMatches = (await engine.search("airdrop", limit: 10)).matches
        #expect(airdropMatches.count >= 2)
        #expect(airdropMatches[0].matchSource == .application)
        #expect(airdropMatches[0].item.name == "AirDrop")
        #expect(airdropMatches[1].matchSource == .systemSetting)
        #expect(airdropMatches[1].id == airDropSettingID)

        let airdrMatches = (await engine.search("airdr", limit: 10)).matches
        #expect(airdrMatches.count >= 2)
        #expect(airdrMatches[0].matchSource == .application)
        #expect(airdrMatches[0].item.name == "AirDrop")
        #expect(airdrMatches[1].matchSource == .systemSetting)
        #expect(airdrMatches[1].id == airDropSettingID)

        let keychainTop = try await Self.top(engine, "keychain")
        #expect(keychainTop.matchSource == .application)
        #expect(keychainTop.item.name == "Keychain Access")

        let finderTop = try await Self.top(engine, "finder")
        #expect(finderTop.matchSource == .application)
        #expect(finderTop.item.name == "Finder")

        let bluetoothMatches = (await engine.search("bluetooth", limit: 10)).matches
        #expect(bluetoothMatches.count >= 2)
        #expect(bluetoothMatches[0].matchSource == .systemSetting)
        #expect(bluetoothMatches[0].item.name == "Bluetooth")
        #expect(bluetoothMatches[1].matchSource == .application)
        #expect(bluetoothMatches[1].item.name == "Bluetooth File Exchange")

        let bluMatches = (await engine.search("blu", limit: 10)).matches
        #expect(bluMatches.count >= 2)
        #expect(bluMatches[0].matchSource == .systemSetting)
        #expect(bluMatches[0].item.name == "Bluetooth")
        #expect(bluMatches[1].matchSource == .application)
        #expect(bluMatches[1].item.name == "Bluetooth File Exchange")

        let calTop = try await Self.top(engine, "cal")
        #expect(calTop.matchSource == .application)
        #expect(calTop.item.name == "Calculator")

        let securityMatches = (await engine.search("security", limit: 10)).matches
        #expect(securityMatches.count >= 2)
        #expect(securityMatches[0].matchSource == .systemSetting)
        #expect(securityMatches[0].item.name == "Privacy & Security")
        let securityMD = try #require(securityMatches.first { $0.item.name == "SECURITY.md" })
        #expect(securityMD.matchSource == .filename)
        #expect(securityMatches[0].score > securityMD.score)

        #expect((try await Self.top(engine, "dark")).item.name == "Appearance")
        #expect((try await Self.top(engine, "privacy")).item.name == "Privacy & Security")
        #expect((try await Self.top(engine, "date and time")).item.name == "Date & Time")

        // Exact-phrase frecency still promotes the user's explicit selection over exact-name app boost.
        engine.recordSelection(query: "airdrop", match: airdropMatches[1])
        let afterSelection = (await engine.search("airdrop", limit: 10)).matches
        #expect(afterSelection[0].matchSource == .systemSetting)
        #expect(afterSelection[0].id == airDropSettingID)
    }
}
