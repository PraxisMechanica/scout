import Foundation
import IOKit.ps

public struct SystemSettingSubPane: Sendable, Hashable {
    public let groupID: String?
    public let title: String
    public let indexTerms: [String]
    public let anchorURL: String?
    public let isPortableOnly: Bool
    public let isDesktopOnly: Bool

    public init(
        groupID: String? = nil,
        title: String,
        indexTerms: [String] = [],
        anchorURL: String? = nil,
        isPortableOnly: Bool = false,
        isDesktopOnly: Bool = false
    ) {
        self.groupID = groupID
        self.title = title
        self.indexTerms = indexTerms
        self.anchorURL = anchorURL
        self.isPortableOnly = isPortableOnly
        self.isDesktopOnly = isDesktopOnly
    }
}

public struct SystemSettingPane: Sendable, Hashable {
    public let bundleID: String
    public let displayName: String
    public let bundlePath: String
    public let settingsURL: String
    public let legacyBundleID: String?
    public let primarySynonyms: [String]
    public let subPanes: [SystemSettingSubPane]
    public let keywords: [String]

    public init(
        bundleID: String,
        displayName: String,
        bundlePath: String,
        settingsURL: String? = nil,
        legacyBundleID: String? = nil,
        primarySynonyms: [String] = [],
        subPanes: [SystemSettingSubPane] = [],
        keywords: [String] = []
    ) {
        self.bundleID = bundleID
        self.displayName = displayName
        self.bundlePath = bundlePath
        self.settingsURL = settingsURL ?? "x-apple.systempreferences:\(bundleID)"
        self.legacyBundleID = legacyBundleID
        self.primarySynonyms = primarySynonyms
        self.subPanes = subPanes
        if !keywords.isEmpty {
            self.keywords = keywords
        } else {
            var derived: [String] = []
            derived.append(contentsOf: primarySynonyms)
            for subPane in subPanes {
                if !subPane.title.isEmpty {
                    derived.append(subPane.title)
                }
                derived.append(contentsOf: subPane.indexTerms)
            }
            self.keywords = deduplicateStrings(derived)
        }
    }
}

public protocol SystemSettingsCatalog: Sendable {
    func loadPanes() -> [SystemSettingPane]
}

public struct StaticSystemSettingsCatalog: SystemSettingsCatalog {
    public let panes: [SystemSettingPane]

    public init(panes: [SystemSettingPane] = Self.samplePanes) {
        self.panes = panes
    }

    public func loadPanes() -> [SystemSettingPane] {
        panes
    }

    public static let samplePanes: [SystemSettingPane] = [
        SystemSettingPane(
            bundleID: "com.apple.BluetoothSettings",
            displayName: "Bluetooth",
            bundlePath: "/System/Library/ExtensionKit/Extensions/Bluetooth.appex",
            legacyBundleID: "com.apple.preferences.Bluetooth",
            primarySynonyms: ["bluetooth"],
            subPanes: [
                SystemSettingSubPane(
                    groupID: "Bluetooth",
                    title: "Bluetooth",
                    indexTerms: ["airpods", "headphones", "wireless", "pair"],
                    anchorURL: "x-apple.systempreferences:com.apple.preferences.Bluetooth"
                ),
            ]
        ),
        SystemSettingPane(
            bundleID: "com.apple.wifi-settings-extension",
            displayName: "Wi-Fi",
            bundlePath: "/System/Library/ExtensionKit/Extensions/Wi-Fi.appex",
            legacyBundleID: "com.apple.preference.network",
            primarySynonyms: ["wifi", "wi-fi"],
            subPanes: [
                SystemSettingSubPane(
                    groupID: "Wi-Fi",
                    title: "Wi-Fi",
                    indexTerms: ["wireless", "hotspot"]
                ),
            ]
        ),
        SystemSettingPane(
            bundleID: "com.apple.Date-Time-Settings.extension",
            displayName: "Date & Time",
            bundlePath: "/System/Library/ExtensionKit/Extensions/DateAndTime Extension.appex",
            legacyBundleID: "com.apple.preference.datetime",
            subPanes: [
                SystemSettingSubPane(
                    groupID: "DateTimePref",
                    title: "Date & Time",
                    indexTerms: ["date and time", "clock", "timezone", "time zone"],
                    anchorURL: "x-apple.systempreferences:com.apple.preference.datetime?DateTimePref"
                ),
            ]
        ),
        SystemSettingPane(
            bundleID: "com.apple.settings.PrivacySecurity.extension",
            displayName: "Privacy & Security",
            bundlePath: "/System/Library/ExtensionKit/Extensions/SecurityPrivacyExtension.appex",
            legacyBundleID: "com.apple.preference.security",
            subPanes: [
                SystemSettingSubPane(
                    groupID: "Privacy_AllFiles",
                    title: "Full Disk Access",
                    indexTerms: ["full disk access", "files", "complete", "disk"],
                    anchorURL: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
                ),
                SystemSettingSubPane(
                    groupID: "Privacy_Calendars",
                    title: "Allow applications to access Calendars",
                    indexTerms: ["calendars", "privacy"],
                    anchorURL: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars"
                ),
                SystemSettingSubPane(
                    groupID: "Privacy_Camera",
                    title: "Allow applications to access the camera",
                    indexTerms: ["camera", "privacy", "access"],
                    anchorURL: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera"
                ),
                SystemSettingSubPane(
                    groupID: "Privacy_Microphone",
                    title: "Allow applications to access the microphone",
                    indexTerms: ["microphone", "privacy", "access"],
                    anchorURL: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
                ),
                SystemSettingSubPane(
                    groupID: "Privacy_ScreenCapture",
                    title: "Screen Recording",
                    indexTerms: ["screen recording", "permissions", "privacy"],
                    anchorURL: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
                ),
                SystemSettingSubPane(
                    groupID: "FDE",
                    title: "FileVault",
                    indexTerms: ["filevault", "encryption", "disk"],
                    anchorURL: "x-apple.systempreferences:com.apple.preference.security?FDE"
                ),
            ]
        ),
        SystemSettingPane(
            bundleID: "com.apple.Displays-Settings.extension",
            displayName: "Displays",
            bundlePath: "/System/Library/ExtensionKit/Extensions/DisplaysExt.appex",
            legacyBundleID: "com.apple.preference.displays",
            subPanes: [
                SystemSettingSubPane(
                    groupID: "displaysDisplayTab",
                    title: "Displays",
                    indexTerms: ["display", "monitor", "resolution", "brightness"]
                ),
                SystemSettingSubPane(
                    groupID: "nightShiftSection",
                    title: "Night Shift",
                    indexTerms: ["night shift", "warm", "color", "true tone"],
                    anchorURL: "x-apple.systempreferences:com.apple.preference.displays?nightShiftSection"
                ),
            ]
        ),
        SystemSettingPane(
            bundleID: "com.apple.Sound-Settings.extension",
            displayName: "Sound",
            bundlePath: "/System/Library/ExtensionKit/Extensions/Sound.appex",
            legacyBundleID: "com.apple.preference.sound",
            subPanes: [
                SystemSettingSubPane(
                    groupID: "output",
                    title: "Sound Output",
                    indexTerms: ["audio", "volume", "speaker", "microphone", "alert sound"]
                ),
            ]
        ),
        SystemSettingPane(
            bundleID: "com.apple.Battery-Settings.extension",
            displayName: "Battery",
            bundlePath: "/System/Library/ExtensionKit/Extensions/PowerPreferences.appex",
            subPanes: [
                SystemSettingSubPane(
                    groupID: "battery",
                    title: "Battery",
                    indexTerms: ["power", "energy", "low power mode", "battery health"]
                ),
            ]
        ),
        SystemSettingPane(
            bundleID: "com.apple.Keyboard-Settings.extension",
            displayName: "Keyboard",
            bundlePath: "/System/Library/ExtensionKit/Extensions/KeyboardSettings.appex",
            legacyBundleID: "com.apple.preference.keyboard",
            subPanes: [
                SystemSettingSubPane(
                    groupID: "shortcutsTab",
                    title: "Keyboard Shortcuts",
                    indexTerms: ["shortcuts", "input sources", "dictation", "key repeat"]
                ),
            ]
        ),
        SystemSettingPane(
            bundleID: "com.apple.Network-Settings.extension",
            displayName: "Network",
            bundlePath: "/System/Library/ExtensionKit/Extensions/Network.appex",
            legacyBundleID: "com.apple.preference.network",
            subPanes: [
                SystemSettingSubPane(
                    groupID: "DNS",
                    title: "DNS servers",
                    indexTerms: ["dns", "vpn", "proxy", "ip", "ethernet", "firewall"],
                    anchorURL: "x-apple.systempreferences:com.apple.preference.network?DNS"
                ),
            ]
        ),
        SystemSettingPane(
            bundleID: "com.apple.Software-Update-Settings.extension",
            displayName: "Software Update",
            bundlePath: "/System/Library/ExtensionKit/Extensions/SoftwareUpdateSettingsExtension.appex",
            subPanes: [
                SystemSettingSubPane(
                    groupID: "updates",
                    title: "Software Update",
                    indexTerms: ["updates", "upgrade", "automatic updates", "beta updates"]
                ),
            ]
        ),
    ]
}

public struct MacOSSystemSettingsCatalog: SystemSettingsCatalog {
    public static let defaultExtensionsDirectory = "/System/Library/ExtensionKit/Extensions"
    private static let settingsExtensionPointID = "com.apple.Settings.extension.ui"

    private static let excludedBundleIDs: Set<String> = [
        "com.apple.FollowUpSettings.FollowUpSettingsExtension",
    ]

    private static let displayNameOverrides: [String: String] = [
        "com.apple.Battery-Settings.extension": "Battery",
        "com.apple.HeadphoneSettings": "Headphones",
    ]

    public static let primarySynonymsByBundleID: [String: [String]] = [
        "com.apple.Appearance-Settings.extension": ["dark", "dark mode", "light mode", "theme"],
    ]

    public static let supplementalSubPanesByBundleID: [String: [SystemSettingSubPane]] = [
        "com.apple.settings.PrivacySecurity.extension": [
            SystemSettingSubPane(
                groupID: "Privacy_AllFiles",
                title: "Full Disk Access",
                indexTerms: ["full disk access", "fda"],
                anchorURL: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
            ),
        ],
        "com.apple.Displays-Settings.extension": [
            SystemSettingSubPane(
                groupID: "nightShiftSection",
                title: "Night Shift",
                indexTerms: ["night shift"],
                anchorURL: "x-apple.systempreferences:com.apple.preference.displays?nightShiftSection"
            ),
        ],
    ]

    public let extensionsDirectory: String
    public let isPortableMac: Bool

    public init(
        extensionsDirectory: String = Self.defaultExtensionsDirectory,
        isPortableMac: Bool = Self.detectIsPortableMac()
    ) {
        self.extensionsDirectory = extensionsDirectory
        self.isPortableMac = isPortableMac
    }

    public static func detectIsPortableMac() -> Bool {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef]
        else {
            return false
        }
        return list.contains { powerSource in
            guard let desc = IOPSGetPowerSourceDescription(snapshot, powerSource)?.takeUnretainedValue() as? [String: Any],
                  let type = desc[kIOPSTypeKey] as? String
            else {
                return false
            }
            return type == kIOPSInternalBatteryType
        }
    }

    public func loadPanes() -> [SystemSettingPane] {
        let fm = FileManager.default
        let dirURL = URL(fileURLWithPath: extensionsDirectory, isDirectory: true)
        guard let urls = try? fm.contentsOfDirectory(
            at: dirURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var panes: [SystemSettingPane] = []
        panes.reserveCapacity(64)
        var seenBundleIDs: Set<String> = []

        for url in urls where url.pathExtension == "appex" {
            let plistURL = url.appendingPathComponent("Contents/Info.plist")
            guard let data = try? Data(contentsOf: plistURL),
                  let dict = try? PropertyListSerialization.propertyList(
                      from: data,
                      options: [],
                      format: nil
                  ) as? [String: Any]
            else {
                continue
            }

            guard let bundleID = (dict["CFBundleIdentifier"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  !bundleID.isEmpty,
                  !Self.excludedBundleIDs.contains(bundleID)
            else {
                continue
            }

            let exAttrs = dict["EXAppExtensionAttributes"] as? [String: Any]
            let nsExt = dict["NSExtension"] as? [String: Any]
            let pointID = (exAttrs?["EXExtensionPointIdentifier"] as? String)
                ?? (nsExt?["NSExtensionPointIdentifier"] as? String)
            guard pointID == Self.settingsExtensionPointID else {
                continue
            }

            let settingsAttrs = exAttrs?["SettingsExtensionAttributes"] as? [String: Any]
            let allowsScheme = (settingsAttrs?["allowsXAppleSystemPreferencesURLScheme"] as? Bool) ?? false
            guard allowsScheme else {
                continue
            }

            guard seenBundleIDs.insert(bundleID).inserted else {
                continue
            }

            let bundle = Bundle(url: url)
            let isEnglish = Self.isEnglishLocalization(bundle: bundle)
            let displayName = Self.resolveDisplayName(
                bundleID: bundleID,
                bundle: bundle,
                bundleURL: url,
                infoDict: dict
            )
            guard !displayName.isEmpty else {
                continue
            }

            let rawLegacy = (settingsAttrs?["legacyBundleIdentifier"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let legacyBundleID = (rawLegacy?.isEmpty == false) ? rawLegacy : nil

            let searchTermsFileName = settingsAttrs?["searchTermsFileName"] as? String
            var subPanes = Self.loadSubPanes(
                bundle: bundle,
                fileName: searchTermsFileName,
                legacyBundleID: legacyBundleID,
                isPortableMac: isPortableMac
            )
            var primarySynonyms: [String] = []
            if isEnglish {
                if let extraSubPanes = Self.supplementalSubPanesByBundleID[bundleID] {
                    subPanes.append(contentsOf: extraSubPanes)
                }
                primarySynonyms = Self.primarySynonymsByBundleID[bundleID] ?? []
            }

            panes.append(
                SystemSettingPane(
                    bundleID: bundleID,
                    displayName: displayName,
                    bundlePath: url.path,
                    legacyBundleID: legacyBundleID,
                    primarySynonyms: primarySynonyms,
                    subPanes: subPanes
                )
            )
        }

        panes.sort { lhs, rhs in
            let cmp = lhs.displayName.localizedCaseInsensitiveCompare(rhs.displayName)
            if cmp != .orderedSame {
                return cmp == .orderedAscending
            }
            return lhs.bundleID < rhs.bundleID
        }
        return panes
    }

    private static func isEnglishLocalization(bundle: Bundle?) -> Bool {
        guard let preferred = bundle?.preferredLocalizations.first?.lowercased() else {
            return true
        }
        return preferred == "en" || preferred.hasPrefix("en-") || preferred.hasPrefix("en_")
    }

    private static func resolveDisplayName(
        bundleID: String,
        bundle: Bundle?,
        bundleURL: URL,
        infoDict: [String: Any]
    ) -> String {
        if let override = displayNameOverrides[bundleID] {
            return override
        }

        let localized = bundle?.localizedInfoDictionary
        let candidates: [Any?] = [
            localized?["CFBundleDisplayName"],
            infoDict["NSPrefPaneIconLabel"],
            infoDict["CFBundleDisplayName"],
            infoDict["CFBundleName"],
            bundleURL.deletingPathExtension().lastPathComponent,
        ]

        for candidate in candidates {
            guard let raw = candidate as? String else { continue }
            let normalized = normalizeDisplayText(raw)
            if !normalized.isEmpty {
                return normalized
            }
        }
        return ""
    }

    private static func loadSubPanes(
        bundle: Bundle?,
        fileName: String?,
        legacyBundleID: String?,
        isPortableMac: Bool
    ) -> [SystemSettingSubPane] {
        guard let rawName = fileName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawName.isEmpty
        else {
            return []
        }

        let baseName = rawName.hasSuffix(".searchTerms")
            ? String(rawName.dropLast(".searchTerms".count))
            : rawName

        guard let termsURL = bundle?.url(forResource: baseName, withExtension: "searchTerms"),
              let data = try? Data(contentsOf: termsURL),
              let plist = try? PropertyListSerialization.propertyList(
                  from: data,
                  options: [],
                  format: nil
              ) as? [String: Any]
        else {
            return []
        }

        var collected: [SystemSettingSubPane] = []
        let sortedGroupKeys = plist.keys.sorted()
        for groupKey in sortedGroupKeys {
            guard let groupDict = plist[groupKey] as? [String: Any],
                  let entries = groupDict["localizableStrings"] as? [[String: Any]]
            else {
                continue
            }

            let trimmedGroupID = groupKey.trimmingCharacters(in: .whitespacesAndNewlines)
            let groupID = trimmedGroupID.isEmpty ? nil : trimmedGroupID
            let anchorURL = makeAnchorURL(legacyBundleID: legacyBundleID, groupID: groupID)

            for entry in entries {
                let isPortableOnly = (entry["portableOnly"] as? Bool) ?? false
                let isDesktopOnly = (entry["desktopOnly"] as? Bool) ?? false
                if isPortableMac && isDesktopOnly {
                    continue
                }
                if !isPortableMac && isPortableOnly {
                    continue
                }

                let title = (entry["title"] as? String).map(normalizeDisplayText) ?? ""
                var indexTerms: [String] = []
                if let indexText = entry["index"] as? String {
                    for part in indexText.split(separator: ",") {
                        let normalized = normalizeDisplayText(String(part))
                        if !normalized.isEmpty {
                            indexTerms.append(normalized)
                        }
                    }
                }
                let dedupedIndex = deduplicateStrings(indexTerms)
                if title.isEmpty && dedupedIndex.isEmpty {
                    continue
                }

                collected.append(
                    SystemSettingSubPane(
                        groupID: groupID,
                        title: title,
                        indexTerms: dedupedIndex,
                        anchorURL: anchorURL,
                        isPortableOnly: isPortableOnly,
                        isDesktopOnly: isDesktopOnly
                    )
                )
            }
        }
        return collected
    }

    private static func makeAnchorURL(legacyBundleID: String?, groupID: String?) -> String? {
        guard let legacy = legacyBundleID, !legacy.isEmpty,
              let group = groupID, !group.isEmpty
        else {
            return nil
        }
        let lowerGroup = group.lowercased()
        if lowerGroup == "main" || lowerGroup == "tutorial" || group.contains("=") || group.contains(" ") {
            return nil
        }
        return "x-apple.systempreferences:\(legacy)?\(group)"
    }
}

public final class SystemSettingsSearchSource: SearchSource, @unchecked Sendable {
    public let sourceID: String = "system-settings"

    // Tier 1: Pane display name & explicit primary synonyms.
    private static let exactOrPrefixNameBoost: Double = 280.0
    private static let wordBoundaryNameBoost: Double = 240.0
    private static let fuzzyNameBoost: Double = 160.0
    private static let exactPrimarySynonymScore: Double = 740.0
    private static let partialPrimarySynonymScore: Double = 580.0

    // Tier 2: Explicit sub-pane titles & compound pane+sub-pane matches.
    private static let exactSubPaneTitleScore: Double = 720.0
    private static let compoundTitleMatchScore: Double = 680.0
    private static let compoundIndexMatchScore: Double = 640.0
    private static let prefixSubPaneTitleScore: Double = 560.0
    private static let wordBoundarySubPaneTitleScore: Double = 540.0
    private static let tokenSubPaneTitleScore: Double = 520.0
    private static let sentenceSubPaneTitleScore: Double = 420.0
    private static let sentenceTokenSubPaneTitleScore: Double = 380.0

    // Tier 3: Incidental .searchTerms index synonyms (strictly below strong filename matches).
    private static let exactIndexTermScore: Double = 440.0
    private static let prefixIndexTermScore: Double = 360.0
    private static let wordBoundaryIndexTermScore: Double = 340.0
    private static let tokenIndexTermScore: Double = 320.0

    private static let minimumPartialQueryLength: Int = 4
    private static let shortExactAcronymAllowlist: Set<String> = [
        "dns", "vpn", "ssh", "ftp", "smb", "ntp", "ram", "cpu", "gpu", "usb", "nfc", "hdr", "fps", "ip",
    ]

    private let catalog: any SystemSettingsCatalog
    private let database: IndexDatabase?
    private let weights: HybridRanker.Weights
    private let lock = NSLock()
    private var cachedPanes: [SystemSettingPane]?

    public init(
        catalog: any SystemSettingsCatalog = MacOSSystemSettingsCatalog(),
        database: IndexDatabase? = nil,
        weights: HybridRanker.Weights = .default
    ) {
        self.catalog = catalog
        self.database = database
        self.weights = weights
    }

    public func search(query: ParsedQuery, limit: Int) async -> [SearchMatch] {
        guard limit > 0, !query.trimmed.isEmpty else {
            return []
        }
        if let kindFilter = query.kindFilter, kindFilter != .systemSetting {
            return []
        }

        let panes = loadCachedPanes()
        guard !panes.isEmpty else {
            return []
        }

        let normalizedQuery = normalizeForMatching(query.trimmed)
        guard !normalizedQuery.isEmpty else {
            return []
        }
        let queryTokens = tokenizeNormalized(normalizedQuery)

        let directPrepared = FuzzyMatcher.prepare(ParsedQuery(normalizeDisplayText(query.trimmed)))
        let normalizedPrepared = FuzzyMatcher.prepare(ParsedQuery(normalizedQuery))

        let frecencySignals = (try? database?.loadFrecencySignals(queryPrefix: query.lowercase)) ?? [:]

        var matches: [SearchMatch] = []
        matches.reserveCapacity(min(limit, panes.count))

        for pane in panes {
            let paneItem = IndexedItem(
                id: stableNegativeID(for: "system-setting:\(pane.bundleID)"),
                path: pane.bundlePath,
                name: pane.displayName,
                kind: .systemSetting
            )

            let displayNameResult = scoreDisplayName(
                pane: pane,
                paneID: paneItem.id,
                normalizedQuery: normalizedQuery,
                directPrepared: directPrepared,
                normalizedPrepared: normalizedPrepared
            )

            let subPaneResult = scoreSubPanesAndSynonyms(
                pane: pane,
                normalizedQuery: normalizedQuery,
                queryTokens: queryTokens
            )

            let chosenLexical: Double
            let chosenRanges: [MatchedRange]
            let chosenSnippet: String?
            let chosenActionURL: String
            let chosenMatchID: String

            switch (displayNameResult, subPaneResult) {
            case let (name?, sub?):
                if sub.isExactTitle || sub.isPrimarySynonym || sub.isCompound {
                    if name.isExactOrPrefix && name.score >= sub.score {
                        chosenLexical = name.score
                        chosenRanges = name.matchedRanges
                        chosenSnippet = nil
                        chosenActionURL = pane.settingsURL
                        chosenMatchID = "setting:\(pane.bundleID)"
                    } else if sub.score > name.score {
                        chosenLexical = sub.score
                        chosenRanges = name.matchedRanges
                        chosenSnippet = sub.snippet
                        chosenActionURL = sub.actionURL ?? pane.settingsURL
                        chosenMatchID = sub.matchID(bundleID: pane.bundleID)
                    } else {
                        chosenLexical = name.score
                        chosenRanges = name.matchedRanges
                        chosenSnippet = nil
                        chosenActionURL = pane.settingsURL
                        chosenMatchID = "setting:\(pane.bundleID)"
                    }
                } else {
                    // Prefer pane displayName match over non-exact sub-pane or incidental index hits.
                    chosenLexical = name.score
                    chosenRanges = name.matchedRanges
                    chosenSnippet = nil
                    chosenActionURL = pane.settingsURL
                    chosenMatchID = "setting:\(pane.bundleID)"
                }
            case let (name?, nil):
                chosenLexical = name.score
                chosenRanges = name.matchedRanges
                chosenSnippet = nil
                chosenActionURL = pane.settingsURL
                chosenMatchID = "setting:\(pane.bundleID)"
            case let (nil, sub?):
                chosenLexical = sub.score
                chosenRanges = []
                chosenSnippet = sub.snippet
                chosenActionURL = sub.actionURL ?? pane.settingsURL
                chosenMatchID = sub.matchID(bundleID: pane.bundleID)
            case (nil, nil):
                continue
            }

            let frecencyScore: Double
            if chosenActionURL == pane.settingsURL && chosenMatchID == "setting:\(pane.bundleID)" {
                frecencyScore = max(
                    HybridRanker.frecencyBoost(for: frecencySignals[chosenActionURL] ?? .zero, weights: weights),
                    HybridRanker.frecencyBoost(for: frecencySignals[pane.bundlePath] ?? .zero, weights: weights)
                )
            } else {
                frecencyScore = max(
                    HybridRanker.frecencyBoost(for: frecencySignals[chosenActionURL] ?? .zero, weights: weights),
                    HybridRanker.frecencyBoost(for: frecencySignals[chosenMatchID] ?? .zero, weights: weights)
                )
            }
            let finalScore = chosenLexical + frecencyScore

            matches.append(
                SearchMatch(
                    id: chosenMatchID,
                    item: paneItem,
                    score: finalScore,
                    lexicalScore: chosenLexical,
                    semanticScore: 0,
                    frecencyScore: frecencyScore,
                    matchedRanges: chosenRanges,
                    snippet: chosenSnippet,
                    matchSource: .systemSetting,
                    actionURL: chosenActionURL
                )
            )
        }

        matches.sort { lhs, rhs in
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            if lhs.lexicalScore != rhs.lexicalScore {
                return lhs.lexicalScore > rhs.lexicalScore
            }
            let lLen = lhs.item.name.utf8.count
            let rLen = rhs.item.name.utf8.count
            if lLen != rLen {
                return lLen < rLen
            }
            return lhs.id < rhs.id
        }

        if matches.count > limit {
            return Array(matches.prefix(limit))
        }
        return matches
    }

    private struct NameMatchCandidate {
        let score: Double
        let matchedRanges: [MatchedRange]
        let isExactOrPrefix: Bool
    }

    private struct SubPaneMatchCandidate {
        let score: Double
        let snippet: String
        let groupID: String?
        let actionURL: String?
        let isExactTitle: Bool
        let isPrimarySynonym: Bool
        let isCompound: Bool
        let priority: Int
        let textLength: Int

        func matchID(bundleID: String) -> String {
            if let groupID, !groupID.isEmpty {
                return "setting:\(bundleID):\(groupID)"
            }
            return "setting:\(bundleID)"
        }
    }

    private func loadCachedPanes() -> [SystemSettingPane] {
        lock.lock()
        defer { lock.unlock() }
        if let cachedPanes {
            return cachedPanes
        }
        let loaded = catalog.loadPanes()
        cachedPanes = loaded
        return loaded
    }

    private func scoreDisplayName(
        pane: SystemSettingPane,
        paneID: Int64,
        normalizedQuery: String,
        directPrepared: FuzzyMatcher.PreparedQuery,
        normalizedPrepared: FuzzyMatcher.PreparedQuery
    ) -> NameMatchCandidate? {
        // Synthetic pathless item prevents FuzzyMatcher from ever matching filesystem paths
        // such as /System/Library/ExtensionKit/Extensions/...
        let syntheticItem = IndexedItem(
            id: paneID,
            path: pane.displayName,
            name: pane.displayName,
            kind: .systemSetting
        )

        let normalizedDisplay = normalizeForMatching(pane.displayName)
        let isWordMatch = containsAtWordBoundary(needle: normalizedQuery, in: normalizedDisplay)

        var best: NameMatchCandidate?

        if let direct = FuzzyMatcher.score(prepared: directPrepared, item: syntheticItem),
           !direct.matchedRanges.isEmpty
        {
            if direct.isExactOrPrefix || isWordMatch || normalizedQuery.count >= Self.minimumPartialQueryLength {
                let boost: Double
                if direct.isExactOrPrefix {
                    boost = Self.exactOrPrefixNameBoost
                } else if isWordMatch {
                    boost = Self.wordBoundaryNameBoost
                } else {
                    boost = Self.fuzzyNameBoost
                }
                best = NameMatchCandidate(
                    score: direct.score + boost,
                    matchedRanges: direct.matchedRanges,
                    isExactOrPrefix: direct.isExactOrPrefix
                )
            }
        }

        if normalizedDisplay != pane.displayName.lowercased() {
            let aliasItem = IndexedItem(
                id: paneID,
                path: normalizedDisplay,
                name: normalizedDisplay,
                kind: .systemSetting
            )
            if let alias = FuzzyMatcher.score(prepared: normalizedPrepared, item: aliasItem),
               !alias.matchedRanges.isEmpty,
               alias.isExactOrPrefix || isWordMatch || normalizedQuery.count >= Self.minimumPartialQueryLength
            {
                let boost: Double
                if alias.isExactOrPrefix {
                    boost = Self.exactOrPrefixNameBoost
                } else if isWordMatch {
                    boost = Self.wordBoundaryNameBoost
                } else {
                    boost = Self.fuzzyNameBoost
                }
                let aliasScore = alias.score + boost
                if best == nil || aliasScore > best!.score {
                    let mappedRanges = mapNormalizedDisplayRanges(
                        normalizedQuery: normalizedQuery,
                        displayName: pane.displayName,
                        isExactOrPrefix: alias.isExactOrPrefix
                    )
                    best = NameMatchCandidate(
                        score: aliasScore,
                        matchedRanges: mappedRanges,
                        isExactOrPrefix: alias.isExactOrPrefix
                    )
                }
            }
        }

        return best
    }

    private func scoreSubPanesAndSynonyms(
        pane: SystemSettingPane,
        normalizedQuery: String,
        queryTokens: [String]
    ) -> SubPaneMatchCandidate? {
        var best: SubPaneMatchCandidate?
        let displayTokens = tokenizeNormalized(normalizeForMatching(pane.displayName))

        func consider(_ candidate: SubPaneMatchCandidate) {
            guard let current = best else {
                best = candidate
                return
            }
            if candidate.priority > current.priority
                || (candidate.priority == current.priority && candidate.score > current.score)
                || (candidate.priority == current.priority
                    && candidate.score == current.score
                    && candidate.textLength < current.textLength)
            {
                best = candidate
            }
        }

        // Tier 1: Explicit primary synonyms (e.g., "dark" -> Appearance).
        for rawSynonym in pane.primarySynonyms {
            let normalized = normalizeForMatching(rawSynonym)
            guard !normalized.isEmpty else { continue }

            if normalizedQuery == normalized {
                consider(
                    SubPaneMatchCandidate(
                        score: Self.exactPrimarySynonymScore,
                        snippet: rawSynonym,
                        groupID: nil,
                        actionURL: nil,
                        isExactTitle: false,
                        isPrimarySynonym: true,
                        isCompound: false,
                        priority: 6,
                        textLength: normalized.count
                    )
                )
            } else if normalizedQuery.count >= Self.minimumPartialQueryLength,
                      normalized.hasPrefix(normalizedQuery)
            {
                consider(
                    SubPaneMatchCandidate(
                        score: Self.partialPrimarySynonymScore,
                        snippet: rawSynonym,
                        groupID: nil,
                        actionURL: nil,
                        isExactTitle: false,
                        isPrimarySynonym: true,
                        isCompound: false,
                        priority: 5,
                        textLength: normalized.count
                    )
                )
            }
        }

        // Structured sub-panes (Tier 2 titles, compound pane+sub-pane, Tier 3 incidental index terms).
        for subPane in pane.subPanes {
            let normalizedTitle = normalizeForMatching(subPane.title)
            let titleTokens = tokenizeNormalized(normalizedTitle)

            // Tier 2: Sub-pane title match.
            if !normalizedTitle.isEmpty {
                if normalizedQuery == normalizedTitle {
                    consider(
                        SubPaneMatchCandidate(
                            score: Self.exactSubPaneTitleScore,
                            snippet: subPane.title,
                            groupID: subPane.groupID,
                            actionURL: subPane.anchorURL,
                            isExactTitle: true,
                            isPrimarySynonym: false,
                            isCompound: false,
                            priority: 6,
                            textLength: normalizedTitle.count
                        )
                    )
                } else if normalizedQuery.count >= Self.minimumPartialQueryLength {
                    if normalizedTitle.hasPrefix(normalizedQuery) {
                        consider(
                            SubPaneMatchCandidate(
                                score: Self.prefixSubPaneTitleScore,
                                snippet: subPane.title,
                                groupID: subPane.groupID,
                                actionURL: subPane.anchorURL,
                                isExactTitle: false,
                                isPrimarySynonym: false,
                                isCompound: false,
                                priority: 4,
                                textLength: normalizedTitle.count
                            )
                        )
                    } else if containsAtWordBoundary(needle: normalizedQuery, in: normalizedTitle) {
                        let isLongSentence = titleTokens.count >= 4
                            && (Double(queryTokens.count) / Double(max(1, titleTokens.count))) < 0.5
                        consider(
                            SubPaneMatchCandidate(
                                score: isLongSentence
                                    ? Self.sentenceSubPaneTitleScore
                                    : Self.wordBoundarySubPaneTitleScore,
                                snippet: subPane.title,
                                groupID: subPane.groupID,
                                actionURL: subPane.anchorURL,
                                isExactTitle: false,
                                isPrimarySynonym: false,
                                isCompound: false,
                                priority: isLongSentence ? 2 : 3,
                                textLength: normalizedTitle.count
                            )
                        )
                    } else if !queryTokens.isEmpty && allQueryTokensMatch(queryTokens, targetTokens: titleTokens) {
                        let isLongSentence = titleTokens.count >= 4
                            && (Double(queryTokens.count) / Double(max(1, titleTokens.count))) < 0.5
                        consider(
                            SubPaneMatchCandidate(
                                score: isLongSentence
                                    ? Self.sentenceTokenSubPaneTitleScore
                                    : Self.tokenSubPaneTitleScore,
                                snippet: subPane.title,
                                groupID: subPane.groupID,
                                actionURL: subPane.anchorURL,
                                isExactTitle: false,
                                isPrimarySynonym: false,
                                isCompound: false,
                                priority: isLongSentence ? 1 : 3,
                                textLength: normalizedTitle.count
                            )
                        )
                    }
                }
            }

            // Tier 3: Incidental index synonyms (capped strictly below strong filename matches).
            var allIndexTokens: [String] = []
            for rawTerm in subPane.indexTerms {
                let normalizedTerm = normalizeForMatching(rawTerm)
                guard !normalizedTerm.isEmpty else { continue }
                let termTokens = tokenizeNormalized(normalizedTerm)
                allIndexTokens.append(contentsOf: termTokens)

                let canMatchExact = normalizedQuery.count >= Self.minimumPartialQueryLength
                    || Self.shortExactAcronymAllowlist.contains(normalizedQuery)

                if normalizedQuery == normalizedTerm && canMatchExact {
                    consider(
                        SubPaneMatchCandidate(
                            score: Self.exactIndexTermScore,
                            snippet: subPane.title.isEmpty ? rawTerm : subPane.title,
                            groupID: subPane.groupID,
                            actionURL: subPane.anchorURL,
                            isExactTitle: false,
                            isPrimarySynonym: false,
                            isCompound: false,
                            priority: 2,
                            textLength: normalizedTerm.count
                        )
                    )
                } else if normalizedQuery.count >= Self.minimumPartialQueryLength {
                    if normalizedTerm.hasPrefix(normalizedQuery) {
                        consider(
                            SubPaneMatchCandidate(
                                score: Self.prefixIndexTermScore,
                                snippet: subPane.title.isEmpty ? rawTerm : subPane.title,
                                groupID: subPane.groupID,
                                actionURL: subPane.anchorURL,
                                isExactTitle: false,
                                isPrimarySynonym: false,
                                isCompound: false,
                                priority: 1,
                                textLength: normalizedTerm.count
                            )
                        )
                    } else if containsAtWordBoundary(needle: normalizedQuery, in: normalizedTerm) {
                        consider(
                            SubPaneMatchCandidate(
                                score: Self.wordBoundaryIndexTermScore,
                                snippet: subPane.title.isEmpty ? rawTerm : subPane.title,
                                groupID: subPane.groupID,
                                actionURL: subPane.anchorURL,
                                isExactTitle: false,
                                isPrimarySynonym: false,
                                isCompound: false,
                                priority: 1,
                                textLength: normalizedTerm.count
                            )
                        )
                    } else if !queryTokens.isEmpty && allQueryTokensMatch(queryTokens, targetTokens: termTokens) {
                        consider(
                            SubPaneMatchCandidate(
                                score: Self.tokenIndexTermScore,
                                snippet: subPane.title.isEmpty ? rawTerm : subPane.title,
                                groupID: subPane.groupID,
                                actionURL: subPane.anchorURL,
                                isExactTitle: false,
                                isPrimarySynonym: false,
                                isCompound: false,
                                priority: 0,
                                textLength: normalizedTerm.count
                            )
                        )
                    }
                }
            }

            // Compound query across pane displayName + sub-pane (e.g. "privacy camera", "network dns").
            if queryTokens.count >= 2 && !displayTokens.isEmpty {
                var matchedDisplayCount = 0
                var remainingTokens: [String] = []
                for qToken in queryTokens {
                    if tokenMatchesAny(qToken, in: displayTokens) {
                        matchedDisplayCount += 1
                    } else {
                        remainingTokens.append(qToken)
                    }
                }
                if matchedDisplayCount > 0 && !remainingTokens.isEmpty {
                    let allRemainingInTitle = allQueryTokensMatch(remainingTokens, targetTokens: titleTokens)
                    let allRemainingInSubPane = allRemainingInTitle
                        || allQueryTokensMatch(remainingTokens, targetTokens: titleTokens + allIndexTokens)
                    if allRemainingInSubPane {
                        let snippet = !subPane.title.isEmpty
                            ? subPane.title
                            : (subPane.indexTerms.first ?? pane.displayName)
                        consider(
                            SubPaneMatchCandidate(
                                score: allRemainingInTitle
                                    ? Self.compoundTitleMatchScore
                                    : Self.compoundIndexMatchScore,
                                snippet: snippet,
                                groupID: subPane.groupID,
                                actionURL: subPane.anchorURL,
                                isExactTitle: false,
                                isPrimarySynonym: false,
                                isCompound: true,
                                priority: 5,
                                textLength: normalizedTitle.isEmpty ? snippet.count : normalizedTitle.count
                            )
                        )
                    }
                }
            }
        }

        // Legacy flat keywords fallback (only when caller provided raw keywords without subPanes).
        if pane.subPanes.isEmpty && !pane.keywords.isEmpty {
            for rawKeyword in pane.keywords {
                let normalizedKeyword = normalizeForMatching(rawKeyword)
                guard !normalizedKeyword.isEmpty else { continue }
                let canMatchExact = normalizedQuery.count >= Self.minimumPartialQueryLength
                    || Self.shortExactAcronymAllowlist.contains(normalizedQuery)
                if normalizedQuery == normalizedKeyword && canMatchExact {
                    consider(
                        SubPaneMatchCandidate(
                            score: Self.exactIndexTermScore,
                            snippet: rawKeyword,
                            groupID: nil,
                            actionURL: nil,
                            isExactTitle: false,
                            isPrimarySynonym: false,
                            isCompound: false,
                            priority: 2,
                            textLength: normalizedKeyword.count
                        )
                    )
                } else if normalizedQuery.count >= Self.minimumPartialQueryLength,
                          normalizedKeyword.hasPrefix(normalizedQuery)
                {
                    consider(
                        SubPaneMatchCandidate(
                            score: Self.prefixIndexTermScore,
                            snippet: rawKeyword,
                            groupID: nil,
                            actionURL: nil,
                            isExactTitle: false,
                            isPrimarySynonym: false,
                            isCompound: false,
                            priority: 1,
                            textLength: normalizedKeyword.count
                        )
                    )
                }
            }
        }

        return best
    }

    private func mapNormalizedDisplayRanges(
        normalizedQuery: String,
        displayName: String,
        isExactOrPrefix: Bool
    ) -> [MatchedRange] {
        let count = displayName.count
        guard count > 0 else { return [] }

        let normalizedDisplay = normalizeForMatching(displayName)
        if isExactOrPrefix && normalizedDisplay == normalizedQuery {
            return [MatchedRange(lowerBound: 0, upperBound: count)]
        }

        let lowerDisplay = displayName.lowercased()
        let queryWords = tokenizeNormalized(normalizedQuery)
        var ranges: [MatchedRange] = []

        for word in queryWords where !word.isEmpty {
            let candidates = word == "and" ? ["and", "&"] : [word]
            for target in candidates {
                if let range = lowerDisplay.range(of: target) {
                    let lower = lowerDisplay.distance(from: lowerDisplay.startIndex, to: range.lowerBound)
                    let upper = lowerDisplay.distance(from: lowerDisplay.startIndex, to: range.upperBound)
                    if lower < upper && upper <= count {
                        ranges.append(MatchedRange(lowerBound: lower, upperBound: upper))
                        break
                    }
                }
            }
        }

        if ranges.isEmpty {
            return [MatchedRange(lowerBound: 0, upperBound: count)]
        }
        return coalesceRanges(ranges, maxCount: count)
    }

    private func coalesceRanges(_ ranges: [MatchedRange], maxCount: Int) -> [MatchedRange] {
        var clamped: [MatchedRange] = []
        clamped.reserveCapacity(ranges.count)
        for range in ranges {
            let lower = max(0, min(range.lowerBound, maxCount))
            let upper = max(0, min(range.upperBound, maxCount))
            if lower < upper {
                clamped.append(MatchedRange(lowerBound: lower, upperBound: upper))
            }
        }
        clamped.sort { lhs, rhs in
            if lhs.lowerBound != rhs.lowerBound {
                return lhs.lowerBound < rhs.lowerBound
            }
            return lhs.upperBound < rhs.upperBound
        }
        guard var current = clamped.first else { return [] }
        var merged: [MatchedRange] = []
        for next in clamped.dropFirst() {
            if next.lowerBound <= current.upperBound {
                current = MatchedRange(
                    lowerBound: current.lowerBound,
                    upperBound: max(current.upperBound, next.upperBound)
                )
            } else {
                merged.append(current)
                current = next
            }
        }
        merged.append(current)
        return merged
    }

    private func containsAtWordBoundary(needle: String, in haystack: String) -> Bool {
        var searchStart = haystack.startIndex
        while searchStart < haystack.endIndex,
              let range = haystack.range(of: needle, range: searchStart..<haystack.endIndex)
        {
            let atBoundary: Bool
            if range.lowerBound == haystack.startIndex {
                atBoundary = true
            } else {
                let prev = haystack[haystack.index(before: range.lowerBound)]
                atBoundary = !prev.isLetter && !prev.isNumber
            }
            if atBoundary {
                return true
            }
            searchStart = haystack.index(after: range.lowerBound)
        }
        return false
    }

    private func tokenMatchesAny(_ qToken: String, in targetTokens: [String]) -> Bool {
        targetTokens.contains { tToken in
            if qToken.count < 2 {
                return tToken == qToken
            }
            return tToken.hasPrefix(qToken)
        }
    }

    private func allQueryTokensMatch(_ queryTokens: [String], targetTokens: [String]) -> Bool {
        guard !targetTokens.isEmpty else { return false }
        return queryTokens.allSatisfy { tokenMatchesAny($0, in: targetTokens) }
    }
}

// MARK: - Text Normalization Helpers

private func deduplicateStrings(_ raw: [String]) -> [String] {
    var seen: Set<String> = []
    var result: [String] = []
    result.reserveCapacity(raw.count)
    for entry in raw {
        let trimmed = normalizeDisplayText(entry)
        guard !trimmed.isEmpty else { continue }
        let key = trimmed.lowercased()
        if seen.insert(key).inserted {
            result.append(trimmed)
        }
    }
    return result
}

private func normalizeDisplayText(_ text: String) -> String {
    var result = String()
    result.reserveCapacity(text.utf8.count)
    for scalar in text.unicodeScalars {
        let value = scalar.value
        if value >= 0x2010 && value <= 0x2015 {
            result.append("-")
        } else if value == 0x00A0 {
            result.append(" ")
        } else {
            result.unicodeScalars.append(scalar)
        }
    }
    return result.trimmingCharacters(in: .whitespacesAndNewlines)
}

private func normalizeForMatching(_ text: String) -> String {
    let base = normalizeDisplayText(text)
        .lowercased()
        .replacingOccurrences(of: "&", with: " and ")
    return base
        .split(whereSeparator: { $0.isWhitespace || $0.isNewline })
        .joined(separator: " ")
}

private func tokenizeNormalized(_ text: String) -> [String] {
    text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
}

private func stableNegativeID(for key: String) -> Int64 {
    var hash: UInt64 = 14_695_981_039_346_656_037
    for byte in key.utf8 {
        hash ^= UInt64(byte)
        hash &*= 1_099_511_628_211
    }
    let magnitude = Int64(bitPattern: hash & 0x7FFF_FFFF_FFFF_FFFF)
    return -(magnitude == 0 ? 1 : magnitude)
}
