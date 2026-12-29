import Foundation
import IOKit.ps

public struct SystemSettingSubPane: Sendable, Hashable {
    public let groupID: String?
    public let title: String
    public let indexTerms: [String]
    public let anchorURL: String?
    public let isPortableOnly: Bool
    public let isDesktopOnly: Bool
    let isCurated: Bool

    public init(
        groupID: String? = nil,
        title: String,
        indexTerms: [String] = [],
        anchorURL: String? = nil,
        isPortableOnly: Bool = false,
        isDesktopOnly: Bool = false
    ) {
        self.init(
            groupID: groupID,
            title: title,
            indexTerms: indexTerms,
            anchorURL: anchorURL,
            isPortableOnly: isPortableOnly,
            isDesktopOnly: isDesktopOnly,
            isCurated: false
        )
    }

    fileprivate init(
        groupID: String?,
        title: String,
        indexTerms: [String],
        anchorURL: String?,
        isPortableOnly: Bool = false,
        isDesktopOnly: Bool = false,
        isCurated: Bool
    ) {
        self.groupID = groupID
        self.title = title
        self.indexTerms = indexTerms
        self.anchorURL = anchorURL
        self.isPortableOnly = isPortableOnly
        self.isDesktopOnly = isDesktopOnly
        self.isCurated = isCurated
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

    private static func sub(
        _ groupID: String,
        _ title: String,
        _ indexTerms: [String],
        url: String? = nil
    ) -> SystemSettingSubPane {
        SystemSettingSubPane(groupID: groupID, title: title, indexTerms: indexTerms, anchorURL: url)
    }

    public static let samplePanes: [SystemSettingPane] = [
        SystemSettingPane(
            bundleID: "com.apple.BluetoothSettings",
            displayName: "Bluetooth",
            bundlePath: "/System/Library/ExtensionKit/Extensions/Bluetooth.appex",
            legacyBundleID: "com.apple.preferences.Bluetooth",
            primarySynonyms: ["bluetooth"],
            subPanes: [
                sub("Bluetooth", "Bluetooth", ["airpods", "headphones", "wireless", "pair"],
                    url: "x-apple.systempreferences:com.apple.preferences.Bluetooth"),
            ]
        ),
        SystemSettingPane(
            bundleID: "com.apple.wifi-settings-extension",
            displayName: "Wi-Fi",
            bundlePath: "/System/Library/ExtensionKit/Extensions/Wi-Fi.appex",
            legacyBundleID: "com.apple.preference.network",
            primarySynonyms: ["wifi", "wi-fi"],
            subPanes: [sub("Wi-Fi", "Wi-Fi", ["wireless", "hotspot"])]
        ),
        SystemSettingPane(
            bundleID: "com.apple.Date-Time-Settings.extension",
            displayName: "Date & Time",
            bundlePath: "/System/Library/ExtensionKit/Extensions/DateAndTime Extension.appex",
            legacyBundleID: "com.apple.preference.datetime",
            subPanes: [
                sub("DateTimePref", "Date & Time", ["date and time", "clock", "timezone", "time zone"],
                    url: "x-apple.systempreferences:com.apple.preference.datetime?DateTimePref"),
            ]
        ),
        SystemSettingPane(
            bundleID: "com.apple.settings.PrivacySecurity.extension",
            displayName: "Privacy & Security",
            bundlePath: "/System/Library/ExtensionKit/Extensions/SecurityPrivacyExtension.appex",
            legacyBundleID: "com.apple.preference.security",
            subPanes: [
                sub("Privacy_AllFiles", "Full Disk Access", ["full disk access", "files", "complete", "disk"],
                    url: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"),
                sub("Privacy_Calendars", "Allow applications to access Calendars", ["calendars", "privacy"],
                    url: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars"),
                sub("Privacy_Camera", "Allow applications to access the camera", ["camera", "privacy", "access"],
                    url: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera"),
                sub("Privacy_Microphone", "Allow applications to access the microphone", ["microphone", "privacy", "access"],
                    url: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"),
                sub("Privacy_ScreenCapture", "Screen Recording", ["screen recording", "permissions", "privacy"],
                    url: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"),
                sub("FDE", "FileVault", ["filevault", "encryption", "disk"],
                    url: "x-apple.systempreferences:com.apple.preference.security?FDE"),
            ]
        ),
        SystemSettingPane(
            bundleID: "com.apple.Displays-Settings.extension",
            displayName: "Displays",
            bundlePath: "/System/Library/ExtensionKit/Extensions/DisplaysExt.appex",
            legacyBundleID: "com.apple.preference.displays",
            subPanes: [
                sub("displaysDisplayTab", "Displays", ["display", "monitor", "resolution", "brightness"]),
                sub("nightShiftSection", "Night Shift", ["night shift", "warm", "color", "true tone"],
                    url: "x-apple.systempreferences:com.apple.preference.displays?nightShiftSection"),
            ]
        ),
        SystemSettingPane(
            bundleID: "com.apple.Sound-Settings.extension",
            displayName: "Sound",
            bundlePath: "/System/Library/ExtensionKit/Extensions/Sound.appex",
            legacyBundleID: "com.apple.preference.sound",
            subPanes: [sub("output", "Sound Output", ["audio", "volume", "speaker", "microphone", "alert sound"])]
        ),
        SystemSettingPane(
            bundleID: "com.apple.Battery-Settings.extension",
            displayName: "Battery",
            bundlePath: "/System/Library/ExtensionKit/Extensions/PowerPreferences.appex",
            subPanes: [sub("battery", "Battery", ["power", "energy", "low power mode", "battery health"])]
        ),
        SystemSettingPane(
            bundleID: "com.apple.Keyboard-Settings.extension",
            displayName: "Keyboard",
            bundlePath: "/System/Library/ExtensionKit/Extensions/KeyboardSettings.appex",
            legacyBundleID: "com.apple.preference.keyboard",
            subPanes: [sub("shortcutsTab", "Keyboard Shortcuts", ["shortcuts", "input sources", "dictation", "key repeat"])]
        ),
        SystemSettingPane(
            bundleID: "com.apple.Network-Settings.extension",
            displayName: "Network",
            bundlePath: "/System/Library/ExtensionKit/Extensions/Network.appex",
            legacyBundleID: "com.apple.preference.network",
            subPanes: [
                sub("DNS", "DNS servers", ["dns", "vpn", "proxy", "ip", "ethernet", "firewall"],
                    url: "x-apple.systempreferences:com.apple.preference.network?DNS"),
            ]
        ),
        SystemSettingPane(
            bundleID: "com.apple.Software-Update-Settings.extension",
            displayName: "Software Update",
            bundlePath: "/System/Library/ExtensionKit/Extensions/SoftwareUpdateSettingsExtension.appex",
            subPanes: [sub("updates", "Software Update", ["updates", "upgrade", "automatic updates", "beta updates"])]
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
        "com.apple.Battery-Settings.extension": ["energy", "energy saver"],
        "com.apple.BluetoothSettings": ["airpods"],
        "com.apple.Software-Update-Settings.extension": ["updates"],
        "com.apple.settings.PrivacySecurity.extension": ["permissions", "permission"],
    ]

    private static func curated(
        _ groupID: String,
        _ title: String,
        _ indexTerms: [String],
        _ anchorURL: String
    ) -> SystemSettingSubPane {
        SystemSettingSubPane(
            groupID: groupID,
            title: title,
            indexTerms: indexTerms,
            anchorURL: anchorURL,
            isCurated: true
        )
    }

    public static let supplementalSubPanesByBundleID: [String: [SystemSettingSubPane]] = [
        "com.apple.settings.PrivacySecurity.extension": [
            curated("Privacy_AllFiles", "Full Disk Access", ["full disk access", "fda"],
                    "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"),
            curated("Privacy_Camera", "Camera", ["camera"],
                    "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera"),
            curated("Privacy_ScreenCapture", "Screen Recording", ["screen recording", "screen capture"],
                    "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"),
        ],
        "com.apple.Date-Time-Settings.extension": [
            curated("TimeZonePref", "Time Zone", ["timezone", "time zone"],
                    "x-apple.systempreferences:com.apple.preference.datetime?TimeZonePref"),
        ],
        "com.apple.Displays-Settings.extension": [
            curated("nightShiftSection", "Night Shift", ["night shift"],
                    "x-apple.systempreferences:com.apple.preference.displays?nightShiftSection"),
        ],
    ]

    public let extensionsDirectory: String
    public let isPortableMac: Bool
    public let preferredLanguages: [String]?

    public init(
        extensionsDirectory: String = Self.defaultExtensionsDirectory,
        isPortableMac: Bool = Self.detectIsPortableMac(),
        preferredLanguages: [String]? = nil
    ) {
        self.extensionsDirectory = extensionsDirectory
        self.isPortableMac = isPortableMac
        self.preferredLanguages = preferredLanguages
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
            let languages = preferredLanguages ?? Locale.preferredLanguages
            let selectedLocalization = bundle.flatMap {
                Bundle.preferredLocalizations(
                    from: $0.localizations,
                    forPreferences: languages
                ).first
            }
            let isEnglish = Self.isEnglishLocalization(selectedLocalization)
            let displayName = Self.resolveDisplayName(
                bundleID: bundleID,
                bundle: bundle,
                bundleURL: url,
                infoDict: dict,
                localization: selectedLocalization,
                isEnglish: isEnglish,
                isPortableMac: isPortableMac
            )
            guard !displayName.isEmpty else {
                continue
            }

            let legacyBundleID = Self.parseLegacyBundleID(
                from: settingsAttrs?["legacyBundleIdentifier"],
                bundleID: bundleID
            )

            let searchTermsFileName = settingsAttrs?["searchTermsFileName"] as? String
            var subPanes = Self.loadSubPanes(
                bundle: bundle,
                fileName: searchTermsFileName,
                legacyBundleID: legacyBundleID,
                localization: selectedLocalization,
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

    private static func isEnglishLocalization(_ localization: String?) -> Bool {
        guard let preferred = localization?.lowercased() else {
            return true
        }
        return preferred == "en" || preferred.hasPrefix("en-") || preferred.hasPrefix("en_")
    }

    private static let genericIdentifierTokens: Set<String> = [
        "com", "apple", "settings", "setting", "extension",
        "preference", "preferences", "pref", "pane", "prefpane", "ui",
    ]

    private static func identifierStemTokens(_ identifier: String) -> Set<String> {
        Set(
            tokenizeNormalized(identifier.lowercased())
                .filter { $0.count >= 2 && !genericIdentifierTokens.contains($0) }
        )
    }

    private static func parseLegacyBundleID(from raw: Any?, bundleID: String) -> String? {
        if let string = raw as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let array = raw as? [String] {
            let candidates = array
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            guard let first = candidates.first else {
                return nil
            }
            if candidates.count == 1 {
                return first
            }

            let targetTokens = identifierStemTokens(bundleID)
            var bestCandidate = first
            var bestOverlap = 0
            for entry in candidates {
                let overlap = identifierStemTokens(entry).intersection(targetTokens).count
                if overlap > bestOverlap {
                    bestOverlap = overlap
                    bestCandidate = entry
                }
            }
            return bestCandidate
        }
        return nil
    }

    private static func firstNonEmpty(_ dict: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let value = dict[key] as? String {
                let normalized = normalizeDisplayText(value)
                if !normalized.isEmpty { return normalized }
            }
        }
        return nil
    }

    private static func localizedTableValue(
        keys: [String],
        table: String,
        bundle: Bundle?,
        localization: String?
    ) -> String? {
        guard let bundle, let localization, !localization.isEmpty else { return nil }

        var locCandidates = [localization]
        if let base = localization.replacingOccurrences(of: "_", with: "-").split(separator: "-").first.map(String.init),
           base != localization
        {
            locCandidates.append(base)
        }

        for loc in locCandidates {
            if let stringsURL = bundle.url(forResource: table, withExtension: "strings", subdirectory: nil, localization: loc),
               let dict = NSDictionary(contentsOf: stringsURL) as? [String: Any],
               let value = firstNonEmpty(dict, keys: keys)
            {
                return value
            }
        }

        if let loctableURL = bundle.url(forResource: table, withExtension: "loctable"),
           let data = try? Data(contentsOf: loctableURL),
           let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
        {
            for loc in locCandidates {
                if let locDict = plist[loc] as? [String: Any], let value = firstNonEmpty(locDict, keys: keys) {
                    return value
                }
            }
        }
        return nil
    }

    private static func resolveDisplayName(
        bundleID: String,
        bundle: Bundle?,
        bundleURL: URL,
        infoDict: [String: Any],
        localization: String?,
        isEnglish: Bool,
        isPortableMac: Bool
    ) -> String {
        if isEnglish, let override = displayNameOverrides[bundleID] {
            return override
        }

        if let localizedName = localizedTableValue(
            keys: ["CFBundleDisplayName", "CFBundleName"],
            table: "InfoPlist",
            bundle: bundle,
            localization: localization
        ) {
            return localizedName
        }

        if bundleID == "com.apple.Battery-Settings.extension" {
            let key = isPortableMac ? "BATTERY_PREF_TITLE" : "ENERGY_SAVER_PREF_TITLE"
            if let label = localizedTableValue(
                keys: [key],
                table: "Localizable",
                bundle: bundle,
                localization: localization
            ) ?? localizedTableValue(
                keys: [key],
                table: "BatteryUI",
                bundle: bundle,
                localization: localization
            ) {
                return label
            }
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
        localization: String?,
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

        let termsURL = localization.flatMap {
            $0.isEmpty ? nil : bundle?.url(forResource: baseName, withExtension: "searchTerms", subdirectory: nil, localization: $0)
        } ?? bundle?.url(forResource: baseName, withExtension: "searchTerms")

        guard let termsURL,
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

            let groupPortableOnly = (groupDict["portableOnly"] as? Bool) ?? false
            let groupDesktopOnly = (groupDict["desktopOnly"] as? Bool) ?? false
            let trimmedGroupID = groupKey.trimmingCharacters(in: .whitespacesAndNewlines)
            let groupID = trimmedGroupID.isEmpty ? nil : trimmedGroupID
            let anchorURL = makeAnchorURL(legacyBundleID: legacyBundleID, groupID: groupID)

            for entry in entries {
                let isPortableOnly = groupPortableOnly || ((entry["portableOnly"] as? Bool) ?? false)
                let isDesktopOnly = groupDesktopOnly || ((entry["desktopOnly"] as? Bool) ?? false)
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
    private static let wholeWordNameFloor: Double = 660.0
    private static let wholeWordNameBoost: Double = 340.0
    private static let exactOrPrefixNameBoost: Double = 280.0
    private static let wordBoundaryNameBoost: Double = 240.0
    private static let fuzzyNameBoost: Double = 160.0
    private static let exactPrimarySynonymScore: Double = 740.0
    private static let partialPrimarySynonymScore: Double = 580.0

    // Tier 2: Explicit sub-pane titles & compound pane+sub-pane matches.
    private static let exactSubPaneTitleScore: Double = 720.0
    private static let compoundExactTitleScore: Double = 710.0
    private static let compoundExactIndexScore: Double = 690.0
    private static let compoundOrderedTitleScore: Double = 680.0
    private static let compoundOrderedIndexScore: Double = 665.0
    private static let compoundTokenTitleScore: Double = 650.0
    private static let compoundTokenIndexScore: Double = 630.0
    private static let exactMultiTokenIndexPhraseScore: Double = 620.0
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

    private static let incidentalFrecencyCap: Double = 60.0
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

            let chosen: (lexical: Double, ranges: [MatchedRange], snippet: String?, actionURL: String, id: String, incidental: Bool)
            switch (displayNameResult, subPaneResult) {
            case let (name?, sub?):
                if (sub.isExactTitle || sub.isPrimarySynonym || sub.isCompound) && sub.score > name.score {
                    chosen = (sub.score, name.matchedRanges, sub.snippet, sub.actionURL ?? pane.settingsURL, sub.matchID(bundleID: pane.bundleID), sub.isIncidental)
                } else {
                    chosen = (name.score, name.matchedRanges, nil, pane.settingsURL, "setting:\(pane.bundleID)", false)
                }
            case let (name?, nil):
                chosen = (name.score, name.matchedRanges, nil, pane.settingsURL, "setting:\(pane.bundleID)", false)
            case let (nil, sub?):
                chosen = (sub.score, [], sub.snippet, sub.actionURL ?? pane.settingsURL, sub.matchID(bundleID: pane.bundleID), sub.isIncidental)
            case (nil, nil):
                continue
            }

            // Strictly isolate Settings frecency to stable `match.id` so distinct sub-panes
            // sharing a fallback URL never leak boosts across each other.
            let rawBoost = HybridRanker.frecencyBoost(
                for: frecencySignals[chosen.id] ?? .zero,
                weights: weights
            )
            let frecencyScore = chosen.incidental ? min(Self.incidentalFrecencyCap, rawBoost) : rawBoost
            matches.append(
                SearchMatch(
                    id: chosen.id,
                    item: paneItem,
                    score: chosen.lexical + frecencyScore,
                    lexicalScore: chosen.lexical,
                    semanticScore: 0,
                    frecencyScore: frecencyScore,
                    matchedRanges: chosen.ranges,
                    snippet: chosen.snippet,
                    matchSource: .systemSetting,
                    actionURL: chosen.actionURL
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
        let isIncidental: Bool
        let isCurated: Bool
        let priority: Int
        let textLength: Int
        let titleLength: Int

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
        let isWholeWordMatch = normalizedQuery.count >= Self.minimumPartialQueryLength
            && containsWholeWord(needle: normalizedQuery, in: normalizedDisplay)

        var best: NameMatchCandidate?

        func computeScore(base: Double, isExactOrPrefix: Bool) -> Double {
            if isWholeWordMatch {
                return max(base, Self.wholeWordNameFloor) + Self.wholeWordNameBoost
            }
            if isExactOrPrefix {
                return base + Self.exactOrPrefixNameBoost
            }
            if isWordMatch {
                return base + Self.wordBoundaryNameBoost
            }
            return base + Self.fuzzyNameBoost
        }

        if let direct = FuzzyMatcher.score(prepared: directPrepared, item: syntheticItem),
           !direct.matchedRanges.isEmpty
        {
            if direct.isExactOrPrefix || isWordMatch || normalizedQuery.count >= Self.minimumPartialQueryLength {
                best = NameMatchCandidate(
                    score: computeScore(base: direct.score, isExactOrPrefix: direct.isExactOrPrefix),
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
                let aliasScore = computeScore(base: alias.score, isExactOrPrefix: alias.isExactOrPrefix)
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

        func emit(
            _ score: Double,
            snippet: String,
            subPane: SystemSettingSubPane? = nil,
            priority: Int,
            length: Int,
            titleLength: Int? = nil,
            isExactTitle: Bool = false,
            isPrimarySynonym: Bool = false,
            isCompound: Bool = false,
            isIncidental: Bool = false,
            isCurated: Bool? = nil
        ) {
            let candidate = SubPaneMatchCandidate(
                score: score,
                snippet: snippet,
                groupID: subPane?.groupID,
                actionURL: subPane?.anchorURL,
                isExactTitle: isExactTitle,
                isPrimarySynonym: isPrimarySynonym,
                isCompound: isCompound,
                isIncidental: isIncidental,
                isCurated: isCurated ?? subPane?.isCurated ?? false,
                priority: priority,
                textLength: length,
                titleLength: titleLength ?? length
            )
            if let c = best,
               (c.priority, c.score, c.isCurated ? 1 : 0, -c.textLength, -c.titleLength)
               >= (candidate.priority, candidate.score, candidate.isCurated ? 1 : 0, -candidate.textLength, -candidate.titleLength)
            {
                return
            }
            best = candidate
        }

        // Tier 1: Explicit primary synonyms (e.g., "dark" -> Appearance, "permissions" -> Privacy & Security).
        for rawSynonym in pane.primarySynonyms {
            let normalized = normalizeForMatching(rawSynonym)
            guard !normalized.isEmpty else { continue }
            if normalizedQuery == normalized {
                emit(Self.exactPrimarySynonymScore, snippet: rawSynonym, priority: 8, length: normalized.count, isPrimarySynonym: true, isCurated: true)
            } else if normalizedQuery.count >= Self.minimumPartialQueryLength, normalized.hasPrefix(normalizedQuery) {
                emit(Self.partialPrimarySynonymScore, snippet: rawSynonym, priority: 7, length: normalized.count, isPrimarySynonym: true, isCurated: true)
            }
        }

        let isShortExactAcronym = Self.shortExactAcronymAllowlist.contains(normalizedQuery)
        let meetsPartialLength = normalizedQuery.count >= Self.minimumPartialQueryLength

        // Structured sub-panes (Tier 2 titles, compound pane+sub-pane, Tier 3 incidental index terms).
        for subPane in pane.subPanes {
            let normalizedTitle = normalizeForMatching(subPane.title)
            let titleTokens = tokenizeNormalized(normalizedTitle)

            // Tier 2: Sub-pane title match.
            if !normalizedTitle.isEmpty {
                let titleLen = normalizedTitle.count
                if normalizedQuery == normalizedTitle {
                    emit(Self.exactSubPaneTitleScore, snippet: subPane.title, subPane: subPane, priority: 8, length: titleLen, isExactTitle: true)
                } else if isShortExactAcronym && containsWholeWord(needle: normalizedQuery, in: normalizedTitle) {
                    emit(Self.wordBoundarySubPaneTitleScore, snippet: subPane.title, subPane: subPane, priority: 4, length: titleLen)
                } else if meetsPartialLength {
                    let isLongSentence = titleTokens.count >= 4
                        && (Double(queryTokens.count) / Double(max(1, titleTokens.count))) < 0.5
                    if normalizedTitle.hasPrefix(normalizedQuery) {
                        emit(Self.prefixSubPaneTitleScore, snippet: subPane.title, subPane: subPane, priority: 5, length: titleLen)
                    } else if containsAtWordBoundary(needle: normalizedQuery, in: normalizedTitle) {
                        emit(isLongSentence ? Self.sentenceSubPaneTitleScore : Self.wordBoundarySubPaneTitleScore,
                             snippet: subPane.title, subPane: subPane, priority: isLongSentence ? 2 : 4, length: titleLen, isIncidental: isLongSentence)
                    } else if !queryTokens.isEmpty && allQueryTokensMatch(queryTokens, targetTokens: titleTokens) {
                        emit(isLongSentence ? Self.sentenceTokenSubPaneTitleScore : Self.tokenSubPaneTitleScore,
                             snippet: subPane.title, subPane: subPane, priority: isLongSentence ? 1 : 4, length: titleLen, isIncidental: isLongSentence)
                    }
                }
            }

            // Tier 3: Incidental index synonyms (single-word matches stay strictly capped <= 440).
            var allIndexTokens: [String] = []
            var normalizedIndexTerms: [String] = []
            normalizedIndexTerms.reserveCapacity(subPane.indexTerms.count)

            for rawTerm in subPane.indexTerms {
                let normalizedTerm = normalizeForMatching(rawTerm)
                guard !normalizedTerm.isEmpty else { continue }
                normalizedIndexTerms.append(normalizedTerm)
                let termTokens = tokenizeNormalized(normalizedTerm)
                allIndexTokens.append(contentsOf: termTokens)

                let snippet = subPane.title.isEmpty ? rawTerm : subPane.title
                let titleLen = normalizedTitle.isEmpty ? normalizedTerm.count : normalizedTitle.count
                if normalizedQuery == normalizedTerm && (meetsPartialLength || isShortExactAcronym) {
                    let isMultiTokenExact = queryTokens.count >= 2
                    emit(isMultiTokenExact ? Self.exactMultiTokenIndexPhraseScore : Self.exactIndexTermScore,
                         snippet: snippet, subPane: subPane, priority: isMultiTokenExact ? 6 : 3,
                         length: normalizedTerm.count, titleLength: titleLen,
                         isIncidental: !(isMultiTokenExact && subPane.isCurated))
                } else if meetsPartialLength {
                    let hit: (score: Double, priority: Int)?
                    if normalizedTerm.hasPrefix(normalizedQuery) {
                        hit = (Self.prefixIndexTermScore, 1)
                    } else if containsAtWordBoundary(needle: normalizedQuery, in: normalizedTerm) {
                        hit = (Self.wordBoundaryIndexTermScore, 1)
                    } else if !queryTokens.isEmpty && allQueryTokensMatch(queryTokens, targetTokens: termTokens) {
                        hit = (Self.tokenIndexTermScore, 0)
                    } else {
                        hit = nil
                    }
                    if let hit {
                        emit(hit.score, snippet: snippet, subPane: subPane, priority: hit.priority,
                             length: normalizedTerm.count, titleLength: titleLen, isIncidental: true)
                    }
                }
            }

            // Compound query across pane displayName + sub-pane (e.g. "privacy screen recording", "network dns").
            // Precedence: exact title > exact index phrase > ordered title phrase > ordered index phrase
            //             > unordered title tokens > unordered combined tokens.
            if queryTokens.count >= 2 && !displayTokens.isEmpty {
                let remainingTokens = queryTokens.filter { !tokenMatchesAny($0, in: displayTokens) }
                if remainingTokens.count < queryTokens.count && !remainingTokens.isEmpty {
                    let remainingPhrase = remainingTokens.joined(separator: " ")
                    let compoundMatch: (priority: Int, score: Double)?
                    if !normalizedTitle.isEmpty && normalizedTitle == remainingPhrase {
                        compoundMatch = (8, Self.compoundExactTitleScore)
                    } else if normalizedIndexTerms.contains(remainingPhrase) {
                        compoundMatch = (7, Self.compoundExactIndexScore)
                    } else if !normalizedTitle.isEmpty && containsWholeWord(needle: remainingPhrase, in: normalizedTitle) {
                        compoundMatch = (6, Self.compoundOrderedTitleScore)
                    } else if normalizedIndexTerms.contains(where: { containsWholeWord(needle: remainingPhrase, in: $0) }) {
                        compoundMatch = (5, Self.compoundOrderedIndexScore)
                    } else if allQueryTokensMatch(remainingTokens, targetTokens: titleTokens) {
                        compoundMatch = (4, Self.compoundTokenTitleScore)
                    } else if allQueryTokensMatch(remainingTokens, targetTokens: titleTokens + allIndexTokens) {
                        compoundMatch = (3, Self.compoundTokenIndexScore)
                    } else {
                        compoundMatch = nil
                    }
                    if let compoundMatch {
                        let snippet = !subPane.title.isEmpty ? subPane.title : (subPane.indexTerms.first ?? pane.displayName)
                        let effectiveLength = normalizedTitle.isEmpty ? snippet.count : normalizedTitle.count
                        emit(compoundMatch.score, snippet: snippet, subPane: subPane,
                             priority: compoundMatch.priority, length: effectiveLength, isCompound: true)
                    }
                }
            }
        }

        // Legacy flat keywords fallback (only when caller provided raw keywords without subPanes).
        if pane.subPanes.isEmpty && !pane.keywords.isEmpty {
            for rawKeyword in pane.keywords {
                let normalizedKeyword = normalizeForMatching(rawKeyword)
                guard !normalizedKeyword.isEmpty else { continue }
                if normalizedQuery == normalizedKeyword && (meetsPartialLength || isShortExactAcronym) {
                    emit(Self.exactIndexTermScore, snippet: rawKeyword, priority: 3, length: normalizedKeyword.count, isIncidental: true)
                } else if meetsPartialLength, normalizedKeyword.hasPrefix(normalizedQuery) {
                    emit(Self.prefixIndexTermScore, snippet: rawKeyword, priority: 1, length: normalizedKeyword.count, isIncidental: true)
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
        containsBoundaryMatch(needle: needle, in: haystack, requireRightBoundary: false)
    }

    private func containsWholeWord(needle: String, in haystack: String) -> Bool {
        containsBoundaryMatch(needle: needle, in: haystack, requireRightBoundary: true)
    }

    private func containsBoundaryMatch(needle: String, in haystack: String, requireRightBoundary: Bool) -> Bool {
        func isBoundary(_ index: String.Index) -> Bool {
            let char = haystack[index]
            return !char.isLetter && !char.isNumber
        }
        var searchStart = haystack.startIndex
        while searchStart < haystack.endIndex,
              let range = haystack.range(of: needle, range: searchStart..<haystack.endIndex)
        {
            let leftOK = range.lowerBound == haystack.startIndex || isBoundary(haystack.index(before: range.lowerBound))
            let rightOK = !requireRightBoundary || range.upperBound == haystack.endIndex || isBoundary(range.upperBound)
            if leftOK && rightOK { return true }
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
