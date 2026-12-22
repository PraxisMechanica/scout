import Foundation

// MARK: - Domain Model & Port

public struct SystemSettingPane: Sendable, Hashable {
    public let bundleID: String
    public let displayName: String
    public let bundlePath: String
    public let settingsURL: String
    public let keywords: [String]

    public init(
        bundleID: String,
        displayName: String,
        bundlePath: String,
        settingsURL: String? = nil,
        keywords: [String] = []
    ) {
        self.bundleID = bundleID
        self.displayName = displayName
        self.bundlePath = bundlePath
        self.settingsURL = settingsURL ?? "x-apple.systempreferences:\(bundleID)"
        self.keywords = keywords
    }
}

public protocol SystemSettingsCatalog: Sendable {
    func loadPanes() -> [SystemSettingPane]
}

// MARK: - Production macOS Adapter

public struct MacOSSystemSettingsCatalog: SystemSettingsCatalog {
    public static let defaultExtensionsDirectory = "/System/Library/ExtensionKit/Extensions"

    private static let settingsExtensionPointID = "com.apple.Settings.extension.ui"
    private static let excludedBundleIDs: Set<String> = [
        "com.apple.FollowUpSettingsExtension",
        "com.apple.FollowUpSettings.FollowUpSettingsExtension",
    ]
    private static let excludedBundleNames: Set<String> = [
        "FollowUpSettingsExtension.appex",
    ]

    private static let supplementalSynonymsByBundleID: [String: [String]] = [
        "com.apple.wifi-settings-extension": [
            "wifi", "wi-fi", "wireless", "internet", "hotspot",
        ],
        "com.apple.Date-Time-Settings.extension": [
            "date and time", "timezone", "time zone", "clock", "24 hour", "ntp",
        ],
        "com.apple.settings.PrivacySecurity.extension": [
            "privacy and security", "full disk access", "permissions",
            "filevault", "gatekeeper", "firewall", "microphone", "camera",
            "screen recording", "accessibility access",
        ],
        "com.apple.Appearance-Settings.extension": [
            "dark mode", "light mode", "theme", "accent color",
        ],
        "com.apple.Displays-Settings.extension": [
            "screen", "monitor", "resolution", "brightness", "night shift",
            "refresh rate", "true tone", "external display",
        ],
        "com.apple.Keyboard-Settings.extension": [
            "shortcuts", "keyboard shortcuts", "key repeat", "input sources",
            "dictation", "fn key", "modifier keys",
        ],
        "com.apple.BluetoothSettings": [
            "wireless", "headphones", "airpods", "pairing",
        ],
        "com.apple.Battery-Settings.extension": [
            "battery", "power", "charging", "low power mode", "battery health", "energy",
        ],
        "com.apple.Sound-Settings.extension": [
            "audio", "volume", "speaker", "microphone", "output", "input", "alert sound",
        ],
        "com.apple.Network-Settings.extension": [
            "ethernet", "dns", "proxy", "ip address", "internet",
        ],
        "com.apple.Lock-Screen-Settings.extension": [
            "screen saver", "sleep", "auto lock", "password",
        ],
        "com.apple.Touch-ID-Settings.extension": [
            "fingerprint", "password", "passcode", "biometrics",
        ],
        "com.apple.Accessibility-Settings.extension": [
            "voiceover", "zoom", "contrast", "captions", "reduce motion",
        ],
        "com.apple.Trackpad-Settings.extension": [
            "tap to click", "gestures", "scrolling", "natural scrolling",
        ],
        "com.apple.Mouse-Settings.extension": [
            "scrolling", "tracking speed", "right click",
        ],
        "com.apple.Notifications-Settings.extension": [
            "alerts", "banners", "badges", "do not disturb",
        ],
        "com.apple.Focus-Settings.extension": [
            "do not disturb", "dnd", "sleep focus",
        ],
        "com.apple.Localization-Settings.extension": [
            "language and region", "locale", "currency", "preferred language",
        ],
        "com.apple.Users-Groups-Settings.extension": [
            "users and groups", "account", "admin", "login password",
        ],
        "com.apple.LoginItems-Settings.extension": [
            "startup items", "open at login", "background items",
        ],
        "com.apple.Sharing-Settings.extension": [
            "file sharing", "screen sharing", "remote login", "ssh", "hostname", "airdrop",
        ],
        "com.apple.Time-Machine-Settings.extension": [
            "backup", "restore", "snapshot",
        ],
        "com.apple.Software-Update-Settings.extension": [
            "update", "macos update", "upgrade", "beta",
        ],
        "com.apple.settings.Storage": [
            "disk space", "storage", "free space", "cleanup",
        ],
        "com.apple.Wallpaper-Settings.extension": [
            "background", "desktop picture", "screen saver",
        ],
        "com.apple.Desktop-Settings.extension": [
            "dock", "menu bar", "hot corners", "stage manager",
        ],
        "com.apple.ControlCenter-Settings.extension": [
            "menu bar", "control center",
        ],
        "com.apple.Startup-Disk-Settings.extension": [
            "boot disk", "startup",
        ],
        "com.apple.Print-Scan-Settings.extension": [
            "printers and scanners", "printer", "scanner", "default printer",
        ],
        "com.apple.NetworkExtensionSettingsUI.NESettingsUIExtension": [
            "vpn", "virtual private network", "wireguard",
        ],
        "com.apple.WalletSettingsExtension": [
            "wallet and apple pay", "apple pay", "cards", "credit card",
        ],
        "com.apple.AirDrop-Handoff-Settings.extension": [
            "airdrop", "handoff", "universal clipboard", "airplay",
        ],
        "com.apple.Siri-Settings.extension": [
            "siri", "apple intelligence",
        ],
        "com.apple.Spotlight-Settings.extension": [
            "spotlight", "search privacy", "indexing",
        ],
        "com.apple.SystemProfiler.AboutExtension": [
            "about this mac", "serial number", "specs", "chip", "memory",
        ],
        "com.apple.Transfer-Reset-Settings.extension": [
            "erase", "factory reset", "migration", "reset mac",
        ],
        "com.apple.Screen-Time-Settings.extension": [
            "app limits", "downtime", "screen time",
        ],
        "com.apple.systempreferences.AppleIDSettings": [
            "icloud", "apple id", "apple account", "sign in", "find my",
        ],
    ]

    public let extensionsDirectory: String

    public init(extensionsDirectory: String = MacOSSystemSettingsCatalog.defaultExtensionsDirectory) {
        self.extensionsDirectory = extensionsDirectory
    }

    public func loadPanes() -> [SystemSettingPane] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: extensionsDirectory) else {
            return []
        }

        var panes: [SystemSettingPane] = []
        var seenBundleIDs: Set<String> = []

        for entry in entries.sorted() {
            guard entry.hasSuffix(".appex") else { continue }
            guard !Self.excludedBundleNames.contains(entry) else { continue }

            let bundlePath = (extensionsDirectory as NSString).appendingPathComponent(entry)
            guard let bundle = Bundle(path: bundlePath) else { continue }
            guard let info = bundle.infoDictionary else { continue }

            guard let extensionAttributes = info["EXAppExtensionAttributes"] as? [String: Any],
                  let pointID = extensionAttributes["EXExtensionPointIdentifier"] as? String,
                  pointID == Self.settingsExtensionPointID,
                  let settingsAttributes = extensionAttributes["SettingsExtensionAttributes"] as? [String: Any],
                  (settingsAttributes["allowsXAppleSystemPreferencesURLScheme"] as? Bool) == true
            else {
                continue
            }

            guard let bundleID = bundle.bundleIdentifier ?? (info["CFBundleIdentifier"] as? String),
                  !bundleID.isEmpty,
                  !Self.excludedBundleIDs.contains(bundleID),
                  !bundleID.contains("FollowUpSettingsExtension"),
                  seenBundleIDs.insert(bundleID).inserted
            else {
                continue
            }

            let rawDisplayName =
                (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
                ?? String(entry.dropLast(".appex".count))

            let displayName = Self.cleanDisplayName(rawDisplayName, bundleID: bundleID)
            guard !displayName.isEmpty else { continue }

            var keywords: [String] = []
            var seenKeywords: Set<String> = []

            func appendKeyword(_ raw: String) {
                let normalized = SystemSettingsText.normalizeKeyword(raw)
                guard !normalized.isEmpty, seenKeywords.insert(normalized).inserted else { return }
                keywords.append(normalized)
            }

            if let searchTermsFileName = settingsAttributes["searchTermsFileName"] as? String,
               !searchTermsFileName.isEmpty,
               let searchTermsURL = bundle.url(forResource: searchTermsFileName, withExtension: "searchTerms")
            {
                for term in Self.parseSearchTerms(at: searchTermsURL) {
                    appendKeyword(term)
                }
            }

            if let synonyms = Self.supplementalSynonymsByBundleID[bundleID] {
                for synonym in synonyms {
                    appendKeyword(synonym)
                }
            }

            panes.append(
                SystemSettingPane(
                    bundleID: bundleID,
                    displayName: displayName,
                    bundlePath: bundlePath,
                    settingsURL: "x-apple.systempreferences:\(bundleID)",
                    keywords: keywords
                )
            )
        }

        return panes.sorted {
            let cmp = $0.displayName.localizedCaseInsensitiveCompare($1.displayName)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return $0.bundleID < $1.bundleID
        }
    }

    private static func cleanDisplayName(_ raw: String, bundleID: String) -> String {
        let cleaned = SystemSettingsText.normalizeTypography(raw)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if bundleID == "com.apple.Battery-Settings.extension", cleaned == "PowerPreferences" {
            return "Battery"
        }
        return cleaned
    }

    private static func parseSearchTerms(at url: URL) -> [String] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        guard let plist = try? PropertyListSerialization.propertyList(
            from: data,
            options: [],
            format: nil
        ),
            let root = plist as? [String: Any]
        else {
            return []
        }

        var collected: [String] = []
        for (_, value) in root {
            guard let section = value as? [String: Any],
                  let entries = section["localizableStrings"] as? [[String: Any]]
            else {
                continue
            }

            for entry in entries {
                if let title = entry["title"] as? String {
                    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        collected.append(trimmed)
                    }
                }
                if let index = entry["index"] as? String {
                    for part in index.split(separator: ",") {
                        let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty {
                            collected.append(trimmed)
                        }
                    }
                }
            }
        }
        return collected
    }
}

// MARK: - Deterministic Test Fixture Adapter

public struct StaticSystemSettingsCatalog: SystemSettingsCatalog {
    public let panes: [SystemSettingPane]

    public init(panes: [SystemSettingPane]) {
        self.panes = panes
    }

    public func loadPanes() -> [SystemSettingPane] {
        panes
    }

    public static let sampleMacOS = StaticSystemSettingsCatalog(panes: [
        SystemSettingPane(
            bundleID: "com.apple.Date-Time-Settings.extension",
            displayName: "Date & Time",
            bundlePath: "/System/Library/ExtensionKit/Extensions/DateAndTime Extension.appex",
            keywords: [
                "date and time", "timezone", "time zone", "clock",
                "set date and time", "set time zone", "24-hour clock", "automatic",
            ]
        ),
        SystemSettingPane(
            bundleID: "com.apple.wifi-settings-extension",
            displayName: "Wi-Fi",
            bundlePath: "/System/Library/ExtensionKit/Extensions/Wi-Fi.appex",
            keywords: [
                "wifi", "wi-fi", "wireless", "internet", "network", "hotspot",
            ]
        ),
        SystemSettingPane(
            bundleID: "com.apple.BluetoothSettings",
            displayName: "Bluetooth",
            bundlePath: "/System/Library/ExtensionKit/Extensions/Bluetooth.appex",
            keywords: [
                "wireless", "headphones", "airpods", "pairing", "devices",
            ]
        ),
        SystemSettingPane(
            bundleID: "com.apple.Keyboard-Settings.extension",
            displayName: "Keyboard",
            bundlePath: "/System/Library/ExtensionKit/Extensions/KeyboardSettings.appex",
            keywords: [
                "shortcuts", "keyboard shortcuts", "key repeat", "input sources",
                "dictation", "modifier keys", "fn key",
            ]
        ),
        SystemSettingPane(
            bundleID: "com.apple.Displays-Settings.extension",
            displayName: "Displays",
            bundlePath: "/System/Library/ExtensionKit/Extensions/DisplaysExt.appex",
            keywords: [
                "screen", "monitor", "resolution", "brightness",
                "night shift", "refresh rate", "true tone",
            ]
        ),
        SystemSettingPane(
            bundleID: "com.apple.settings.PrivacySecurity.extension",
            displayName: "Privacy & Security",
            bundlePath: "/System/Library/ExtensionKit/Extensions/SecurityPrivacyExtension.appex",
            keywords: [
                "privacy and security", "full disk access", "permissions",
                "camera", "microphone", "screen recording", "filevault", "firewall",
            ]
        ),
        SystemSettingPane(
            bundleID: "com.apple.Sound-Settings.extension",
            displayName: "Sound",
            bundlePath: "/System/Library/ExtensionKit/Extensions/Sound.appex",
            keywords: [
                "audio", "volume", "speaker", "microphone", "output", "input", "alert sound",
            ]
        ),
        SystemSettingPane(
            bundleID: "com.apple.Battery-Settings.extension",
            displayName: "Battery",
            bundlePath: "/System/Library/ExtensionKit/Extensions/PowerPreferences.appex",
            keywords: [
                "power", "charging", "low power mode", "battery health", "energy",
            ]
        ),
        SystemSettingPane(
            bundleID: "com.apple.Appearance-Settings.extension",
            displayName: "Appearance",
            bundlePath: "/System/Library/ExtensionKit/Extensions/Appearance.appex",
            keywords: [
                "dark mode", "light mode", "theme", "accent color", "sidebar icon size",
            ]
        ),
    ])
}

// MARK: - Search Source

public final class SystemSettingsSearchSource: SearchSource, @unchecked Sendable {
    public let sourceID: String = "system-settings"

    private struct PreparedKeyword: Sendable {
        let display: String
        let normalized: String
        let hyphenStripped: String
        let tokens: [String]
    }

    private struct PreparedPane: Sendable {
        let pane: SystemSettingPane
        let stableID: Int64
        let lowercaseName: String
        let lowercasePath: String
        let charMask: UInt64
        let normalizedName: String
        let hyphenStrippedName: String
        let nameTokens: [String]
        let fuzzyItem: IndexedItem
        let keywords: [PreparedKeyword]
    }

    private let catalog: any SystemSettingsCatalog
    private let lock = NSLock()
    private var cachedPanes: [PreparedPane]?

    public init(catalog: any SystemSettingsCatalog = MacOSSystemSettingsCatalog()) {
        self.catalog = catalog
    }

    public func search(query: ParsedQuery, limit: Int) async -> [SearchMatch] {
        guard limit > 0, !query.lowercase.isEmpty else { return [] }
        if let kindFilter = query.kindFilter, kindFilter != .systemSetting {
            return []
        }

        let normQuery = SystemSettingsText.normalizeForMatching(query.lowercase)
        guard !normQuery.isEmpty else { return [] }
        let strippedQuery = SystemSettingsText.stripHyphens(normQuery)
        let queryTokens = normQuery.split(separator: " ").map(String.init)
        let preparedFuzzy = FuzzyMatcher.prepare(
            ParsedQuery.parse(normQuery)
        )

        let panes = loadPreparedPanes()
        var matches: [SearchMatch] = []
        matches.reserveCapacity(min(limit, panes.count))

        for entry in panes {
            let scoreResult = Self.score(
                entry: entry,
                normQuery: normQuery,
                strippedQuery: strippedQuery,
                queryTokens: queryTokens,
                preparedFuzzy: preparedFuzzy
            )
            guard let (score, ranges, subtitle) = scoreResult else { continue }

            let item = IndexedItem(
                id: entry.stableID,
                path: entry.pane.bundlePath,
                name: entry.pane.displayName,
                lowercaseName: entry.lowercaseName,
                lowercasePath: entry.lowercasePath,
                parentName: subtitle,
                ext: "appex",
                kind: .systemSetting,
                modifiedAt: 0,
                size: 0,
                charMask: entry.charMask
            )

            matches.append(
                SearchMatch(
                    id: "systemSetting:\(entry.pane.bundleID)",
                    item: item,
                    score: score,
                    lexicalScore: score,
                    semanticScore: 0,
                    frecencyScore: 0,
                    matchedRanges: ranges,
                    snippet: nil,
                    matchSource: .systemSetting,
                    actionURL: entry.pane.settingsURL,
                    copyValue: nil
                )
            )
        }

        matches.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            let nameCmp = lhs.item.name.localizedCaseInsensitiveCompare(rhs.item.name)
            if nameCmp != .orderedSame { return nameCmp == .orderedAscending }
            return lhs.id < rhs.id
        }

        if matches.count > limit {
            return Array(matches.prefix(limit))
        }
        return matches
    }

    private func loadPreparedPanes() -> [PreparedPane] {
        lock.lock()
        if let existing = cachedPanes {
            lock.unlock()
            return existing
        }
        lock.unlock()

        let loaded = catalog.loadPanes().map(Self.preparePane)

        lock.lock()
        defer { lock.unlock() }
        if let existing = cachedPanes {
            return existing
        }
        cachedPanes = loaded
        return loaded
    }

    private static func preparePane(_ pane: SystemSettingPane) -> PreparedPane {
        let displayName = SystemSettingsText.normalizeTypography(pane.displayName)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedPane = SystemSettingPane(
            bundleID: pane.bundleID,
            displayName: displayName.isEmpty ? pane.displayName : displayName,
            bundlePath: pane.bundlePath,
            settingsURL: pane.settingsURL,
            keywords: pane.keywords
        )

        let lowerName = normalizedPane.displayName.lowercased()
        let lowerPath = normalizedPane.bundlePath.lowercased()
        let nameMask = PathTokenizer.charMask(for: lowerName)
        let fullMask = nameMask | PathTokenizer.charMask(for: lowerPath)

        let normalizedName = SystemSettingsText.normalizeForMatching(lowerName)
        let hyphenStrippedName = SystemSettingsText.stripHyphens(normalizedName)
        let nameTokens = normalizedName.split(separator: " ").map(String.init)

        // Score FuzzyMatcher exclusively against the display name so bundle paths
        // (e.g. "/System/Library/ExtensionKit/Extensions/...") never cause false matches.
        let fuzzyItem = IndexedItem(
            id: 0,
            path: normalizedPane.displayName,
            name: normalizedPane.displayName,
            lowercaseName: lowerName,
            lowercasePath: lowerName,
            parentName: "",
            ext: "",
            kind: .systemSetting,
            modifiedAt: 0,
            size: 0,
            charMask: nameMask
        )

        var seenNorm: Set<String> = []
        var preparedKeywords: [PreparedKeyword] = []
        for rawKeyword in normalizedPane.keywords {
            let trimmed = SystemSettingsText.normalizeTypography(rawKeyword)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let norm = SystemSettingsText.normalizeForMatching(trimmed)
            guard !norm.isEmpty, seenNorm.insert(norm).inserted else { continue }
            preparedKeywords.append(
                PreparedKeyword(
                    display: SystemSettingsText.formatSubtitleKeyword(trimmed),
                    normalized: norm,
                    hyphenStripped: SystemSettingsText.stripHyphens(norm),
                    tokens: norm.split(separator: " ").map(String.init)
                )
            )
        }

        return PreparedPane(
            pane: normalizedPane,
            stableID: stableNegativeID(for: "systemSetting:\(normalizedPane.bundleID)"),
            lowercaseName: lowerName,
            lowercasePath: lowerPath,
            charMask: fullMask,
            normalizedName: normalizedName,
            hyphenStrippedName: hyphenStrippedName,
            nameTokens: nameTokens,
            fuzzyItem: fuzzyItem,
            keywords: preparedKeywords
        )
    }

    private static func score(
        entry: PreparedPane,
        normQuery: String,
        strippedQuery: String,
        queryTokens: [String],
        preparedFuzzy: FuzzyMatcher.PreparedQuery
    ) -> (score: Double, ranges: [MatchedRange], subtitle: String)? {
        let defaultSubtitle = "System Settings"
        let displayName = entry.pane.displayName

        // 1. Exact normalized title match (including & <-> and, hyphen folding).
        if normQuery == entry.normalizedName || strippedQuery == entry.hyphenStrippedName {
            let ranges = displayName.isEmpty
                ? []
                : [MatchedRange(lowerBound: 0, upperBound: displayName.count)]
            return (950.0, ranges, defaultSubtitle)
        }

        // 2. Prefix title match.
        if entry.normalizedName.hasPrefix(normQuery)
            || (!strippedQuery.isEmpty && entry.hyphenStrippedName.hasPrefix(strippedQuery))
        {
            let ratio = Double(normQuery.count) / Double(max(1, entry.normalizedName.count))
            let prefixScore = min(860.0, 760.0 + ratio * 100.0)
            let ranges = SystemSettingsText.prefixHighlightRanges(
                in: displayName,
                matchingNormalizedPrefix: normQuery
            )
            return (prefixScore, ranges, defaultSubtitle)
        }

        // 3. Multi-word token or FuzzyMatcher match on display title.
        var bestTitle: (Double, [MatchedRange])?

        if queryTokens.count > 1, !entry.nameTokens.isEmpty {
            let allMatchPrefix = queryTokens.allSatisfy { qTok in
                let qStripped = SystemSettingsText.stripHyphens(qTok)
                return entry.nameTokens.contains { nTok in
                    nTok.hasPrefix(qTok)
                        || (!qStripped.isEmpty
                            && SystemSettingsText.stripHyphens(nTok).hasPrefix(qStripped))
                }
            }
            if allMatchPrefix {
                let coverage = Double(normQuery.count) / Double(max(1, entry.normalizedName.count))
                let tokenScore = min(820.0, 700.0 + coverage * 120.0)
                let ranges = FuzzyMatcher.score(prepared: preparedFuzzy, item: entry.fuzzyItem)?.matchedRanges ?? []
                bestTitle = (tokenScore, ranges)
            }
        }

        if bestTitle == nil,
           let fuzzy = FuzzyMatcher.score(prepared: preparedFuzzy, item: entry.fuzzyItem)
        {
            // Scale FuzzyMatcher score (~1...700) into 620...810 for strong title hits,
            // filtering out weak typo-only accidents on short queries.
            if normQuery.count >= 2 && fuzzy.score >= 120.0 {
                let scaled = min(810.0, max(620.0, 620.0 + ((fuzzy.score - 120.0) / 580.0) * 190.0))
                bestTitle = (scaled, fuzzy.matchedRanges)
            }
        }

        // 4. Keyword match from Apple .searchTerms & everyday synonyms.
        let bestKeyword = scoreKeywords(
            entry.keywords,
            normQuery: normQuery,
            strippedQuery: strippedQuery
        )

        if let title = bestTitle, let keyword = bestKeyword {
            if title.0 >= keyword.0 {
                return (title.0, title.1, defaultSubtitle)
            }
            return (keyword.0, [], "System Settings · \(keyword.1)")
        }
        if let title = bestTitle {
            return (title.0, title.1, defaultSubtitle)
        }
        if let keyword = bestKeyword {
            return (keyword.0, [], "System Settings · \(keyword.1)")
        }

        return nil
    }

    private static func scoreKeywords(
        _ keywords: [PreparedKeyword],
        normQuery: String,
        strippedQuery: String
    ) -> (Double, String)? {
        guard normQuery.count >= 2 else { return nil }

        var bestScore: Double = 0
        var bestDisplay: String?

        for kw in keywords {
            let candidate: Double
            if normQuery == kw.normalized || strippedQuery == kw.hyphenStripped {
                candidate = 740.0
            } else if kw.normalized.hasPrefix(normQuery)
                || (!strippedQuery.isEmpty && kw.hyphenStripped.hasPrefix(strippedQuery))
            {
                let ratio = Double(normQuery.count) / Double(max(1, kw.normalized.count))
                candidate = min(710.0, 640.0 + ratio * 70.0)
            } else if kw.tokens.contains(where: { tok in
                tok == normQuery
                    || (!strippedQuery.isEmpty && SystemSettingsText.stripHyphens(tok) == strippedQuery)
            }) {
                candidate = 630.0
            } else if normQuery.count >= 3
                && kw.tokens.contains(where: { tok in
                    tok.hasPrefix(normQuery)
                        || (!strippedQuery.isEmpty
                            && SystemSettingsText.stripHyphens(tok).hasPrefix(strippedQuery))
                })
            {
                candidate = 595.0
            } else if normQuery.count >= 3
                && (kw.normalized.contains(normQuery)
                    || (!strippedQuery.isEmpty && kw.hyphenStripped.contains(strippedQuery)))
            {
                candidate = 560.0
            } else {
                continue
            }

            if candidate > bestScore {
                bestScore = candidate
                bestDisplay = kw.display
            } else if candidate == bestScore,
                      let current = bestDisplay,
                      kw.display.count < current.count
            {
                bestDisplay = kw.display
            }
        }

        guard let display = bestDisplay, bestScore > 0 else { return nil }
        return (bestScore, display)
    }

    private static func stableNegativeID(for key: String) -> Int64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        let magnitude = Int64(bitPattern: hash & 0x7FFF_FFFF_FFFF_FFFF)
        return -(magnitude == 0 ? 1 : magnitude)
    }
}

// MARK: - Text Normalization Helpers

private enum SystemSettingsText {
    static func normalizeTypography(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        var result = ""
        result.reserveCapacity(text.utf8.count)
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x2010...0x2015:
                result.append("-")
            case 0x00A0:
                result.append(" ")
            default:
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    static func normalizeKeyword(_ raw: String) -> String {
        collapseWhitespace(normalizeTypography(raw).lowercased())
    }

    static func normalizeForMatching(_ text: String) -> String {
        let typographic = normalizeTypography(text).lowercased()
        var replaced = ""
        replaced.reserveCapacity(typographic.utf8.count + 4)
        for char in typographic {
            if char == "&" {
                replaced.append(" and ")
            } else {
                replaced.append(char)
            }
        }
        return collapseWhitespace(replaced)
    }

    static func stripHyphens(_ text: String) -> String {
        guard text.contains("-") else { return text }
        var result = ""
        result.reserveCapacity(text.utf8.count)
        for char in text where char != "-" {
            result.append(char)
        }
        return result
    }

    static func collapseWhitespace(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.utf8.count)
        var lastWasSpace = true
        for char in text {
            if char.isWhitespace {
                if !lastWasSpace {
                    result.append(" ")
                    lastWasSpace = true
                }
            } else {
                result.append(char)
                lastWasSpace = false
            }
        }
        if result.hasSuffix(" ") {
            result.removeLast()
        }
        return result
    }

    static func formatSubtitleKeyword(_ raw: String) -> String {
        let collapsed = collapseWhitespace(raw)
        guard let first = collapsed.first else { return collapsed }
        if collapsed == collapsed.lowercased() {
            return String(first).uppercased() + collapsed.dropFirst()
        }
        return collapsed
    }

    static func prefixHighlightRanges(
        in displayName: String,
        matchingNormalizedPrefix normQuery: String
    ) -> [MatchedRange] {
        guard !displayName.isEmpty, !normQuery.isEmpty else { return [] }

        let targetChars = Array(normQuery)
        let targetStripped = Array(stripHyphens(normQuery))
        let displayChars = Array(displayName)

        func matchEnd(stripTargetHyphens: Bool) -> Int? {
            let queryArr = stripTargetHyphens ? targetStripped : targetChars
            guard !queryArr.isEmpty else { return nil }

            var qi = 0
            var lastWasSpace = true
            for di in displayChars.indices {
                let raw = String(displayChars[di]).lowercased()
                let expanded: String
                if raw == "&" {
                    expanded = lastWasSpace ? "and" : " and"
                } else {
                    expanded = raw
                }

                for ch in expanded {
                    if stripTargetHyphens && ch == "-" {
                        continue
                    }
                    if ch.isWhitespace {
                        if lastWasSpace { continue }
                        lastWasSpace = true
                        if qi < queryArr.count && queryArr[qi] == " " {
                            qi += 1
                        } else if qi < queryArr.count {
                            return nil
                        }
                    } else {
                        lastWasSpace = false
                        if qi < queryArr.count && queryArr[qi] == ch {
                            qi += 1
                        } else {
                            return nil
                        }
                    }

                    if qi == queryArr.count {
                        return di + 1
                    }
                }
            }
            return nil
        }

        if let end = matchEnd(stripTargetHyphens: false) {
            return [MatchedRange(lowerBound: 0, upperBound: min(end, displayChars.count))]
        }
        if let end = matchEnd(stripTargetHyphens: true) {
            return [MatchedRange(lowerBound: 0, upperBound: min(end, displayChars.count))]
        }
        return []
    }
}
