import Foundation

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
            keywords: ["bluetooth", "airpods", "headphones", "wireless", "pair"]
        ),
        SystemSettingPane(
            bundleID: "com.apple.wifi-settings-extension",
            displayName: "Wi-Fi",
            bundlePath: "/System/Library/ExtensionKit/Extensions/Wi-Fi.appex",
            keywords: ["wifi", "wi-fi", "wireless", "hotspot"]
        ),
        SystemSettingPane(
            bundleID: "com.apple.Date-Time-Settings.extension",
            displayName: "Date & Time",
            bundlePath: "/System/Library/ExtensionKit/Extensions/DateAndTime Extension.appex",
            keywords: ["date and time", "clock", "timezone", "time zone"]
        ),
        SystemSettingPane(
            bundleID: "com.apple.settings.PrivacySecurity.extension",
            displayName: "Privacy & Security",
            bundlePath: "/System/Library/ExtensionKit/Extensions/SecurityPrivacyExtension.appex",
            keywords: [
                "privacy and security",
                "Full Disk Access",
                "Calendars",
                "camera",
                "microphone",
                "screen recording",
                "permissions",
                "FileVault",
            ]
        ),
        SystemSettingPane(
            bundleID: "com.apple.Displays-Settings.extension",
            displayName: "Displays",
            bundlePath: "/System/Library/ExtensionKit/Extensions/DisplaysExt.appex",
            keywords: ["display", "monitor", "resolution", "Night Shift", "True Tone", "brightness"]
        ),
        SystemSettingPane(
            bundleID: "com.apple.Sound-Settings.extension",
            displayName: "Sound",
            bundlePath: "/System/Library/ExtensionKit/Extensions/Sound.appex",
            keywords: ["audio", "volume", "speaker", "microphone", "alert sound"]
        ),
        SystemSettingPane(
            bundleID: "com.apple.Battery-Settings.extension",
            displayName: "Battery",
            bundlePath: "/System/Library/ExtensionKit/Extensions/PowerPreferences.appex",
            keywords: ["power", "energy", "low power mode", "battery health"]
        ),
        SystemSettingPane(
            bundleID: "com.apple.Keyboard-Settings.extension",
            displayName: "Keyboard",
            bundlePath: "/System/Library/ExtensionKit/Extensions/KeyboardSettings.appex",
            keywords: ["shortcuts", "input sources", "dictation", "key repeat"]
        ),
        SystemSettingPane(
            bundleID: "com.apple.Network-Settings.extension",
            displayName: "Network",
            bundlePath: "/System/Library/ExtensionKit/Extensions/Network.appex",
            keywords: ["vpn", "dns", "proxy", "ip", "ethernet", "firewall"]
        ),
        SystemSettingPane(
            bundleID: "com.apple.Software-Update-Settings.extension",
            displayName: "Software Update",
            bundlePath: "/System/Library/ExtensionKit/Extensions/SoftwareUpdateSettingsExtension.appex",
            keywords: ["updates", "upgrade", "automatic updates", "beta updates"]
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

    public static let supplementalSynonymsByBundleID: [String: [String]] = [
        "com.apple.BluetoothSettings": ["bluetooth", "airpods", "headphones"],
        "com.apple.wifi-settings-extension": ["wifi", "wi-fi", "wireless"],
        "com.apple.Date-Time-Settings.extension": ["date and time", "clock", "timezone", "time zone"],
        "com.apple.settings.PrivacySecurity.extension": [
            "privacy and security",
            "full disk access",
            "camera",
            "microphone",
            "screen recording",
            "permissions",
        ],
        "com.apple.Displays-Settings.extension": ["display", "monitor", "resolution", "night shift"],
        "com.apple.Sound-Settings.extension": ["audio", "volume", "speaker"],
        "com.apple.Battery-Settings.extension": ["power", "energy"],
        "com.apple.Network-Settings.extension": ["vpn", "dns", "proxy", "ip"],
        "com.apple.Software-Update-Settings.extension": ["updates"],
    ]

    public let extensionsDirectory: String

    public init(extensionsDirectory: String = Self.defaultExtensionsDirectory) {
        self.extensionsDirectory = extensionsDirectory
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

            let displayName = Self.resolveDisplayName(bundleID: bundleID, bundleURL: url, infoDict: dict)
            guard !displayName.isEmpty else {
                continue
            }

            let searchTermsFileName = settingsAttrs?["searchTermsFileName"] as? String
            let fileKeywords = Self.loadSearchTerms(bundleURL: url, fileName: searchTermsFileName)
            let supplemental = Self.supplementalSynonymsByBundleID[bundleID] ?? []
            let keywords = Self.deduplicateKeywords(fileKeywords + supplemental)

            panes.append(
                SystemSettingPane(
                    bundleID: bundleID,
                    displayName: displayName,
                    bundlePath: url.path,
                    keywords: keywords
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

    private static func resolveDisplayName(
        bundleID: String,
        bundleURL: URL,
        infoDict: [String: Any]
    ) -> String {
        if let override = displayNameOverrides[bundleID] {
            return override
        }

        let localized = Bundle(url: bundleURL)?.localizedInfoDictionary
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

    private static func loadSearchTerms(bundleURL: URL, fileName: String?) -> [String] {
        guard let rawName = fileName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawName.isEmpty
        else {
            return []
        }

        let baseName = rawName.hasSuffix(".searchTerms")
            ? String(rawName.dropLast(".searchTerms".count))
            : rawName
        let termsURL = bundleURL
            .appendingPathComponent("Contents/Resources/en.lproj", isDirectory: true)
            .appendingPathComponent("\(baseName).searchTerms")

        guard let data = try? Data(contentsOf: termsURL),
              let plist = try? PropertyListSerialization.propertyList(
                  from: data,
                  options: [],
                  format: nil
              ) as? [String: Any]
        else {
            return []
        }

        var collected: [String] = []
        for groupValue in plist.values {
            guard let groupDict = groupValue as? [String: Any],
                  let entries = groupDict["localizableStrings"] as? [[String: Any]]
            else {
                continue
            }
            for entry in entries {
                if let title = entry["title"] as? String {
                    let normalized = normalizeDisplayText(title)
                    if !normalized.isEmpty {
                        collected.append(normalized)
                    }
                }
                if let indexText = entry["index"] as? String {
                    for part in indexText.split(separator: ",") {
                        let normalized = normalizeDisplayText(String(part))
                        if !normalized.isEmpty {
                            collected.append(normalized)
                        }
                    }
                }
            }
        }
        return collected
    }

    private static func deduplicateKeywords(_ rawKeywords: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        result.reserveCapacity(rawKeywords.count)
        for keyword in rawKeywords {
            let trimmed = normalizeDisplayText(keyword)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                result.append(trimmed)
            }
        }
        return result
    }
}

public final class SystemSettingsSearchSource: SearchSource, @unchecked Sendable {
    public let sourceID: String = "system-settings"

    private static let exactOrPrefixNameBoost: Double = 320.0
    private static let fuzzyNameBoost: Double = 200.0
    private static let exactKeywordBaseScore: Double = 680.0
    private static let exactKeywordBoost: Double = 160.0
    private static let partialKeywordBaseScore: Double = 540.0
    private static let partialKeywordBoost: Double = 80.0
    private static let minimumPartialKeywordQueryLength: Int = 4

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
                paneItem: paneItem,
                normalizedQuery: normalizedQuery,
                directPrepared: directPrepared,
                normalizedPrepared: normalizedPrepared
            )

            let keywordResult = scoreKeywords(
                pane: pane,
                normalizedQuery: normalizedQuery,
                queryTokens: queryTokens
            )

            let chosenLexical: Double
            let chosenRanges: [MatchedRange]
            let chosenSnippet: String?

            switch (displayNameResult, keywordResult) {
            case let (name?, keyword?):
                if keyword.isExact && !name.isExactOrPrefix && keyword.score > name.score {
                    chosenLexical = keyword.score
                    chosenRanges = name.matchedRanges
                    chosenSnippet = keyword.snippet
                } else if name.score >= keyword.score {
                    chosenLexical = name.score
                    chosenRanges = name.matchedRanges
                    chosenSnippet = nil
                } else {
                    chosenLexical = keyword.score
                    chosenRanges = name.matchedRanges
                    chosenSnippet = keyword.snippet
                }
            case let (name?, nil):
                chosenLexical = name.score
                chosenRanges = name.matchedRanges
                chosenSnippet = nil
            case let (nil, keyword?):
                chosenLexical = keyword.score
                chosenRanges = []
                chosenSnippet = keyword.snippet
            case (nil, nil):
                continue
            }

            let frecencyScore = max(
                HybridRanker.frecencyBoost(for: frecencySignals[pane.settingsURL] ?? .zero, weights: weights),
                HybridRanker.frecencyBoost(for: frecencySignals[pane.bundlePath] ?? .zero, weights: weights)
            )
            let finalScore = chosenLexical + frecencyScore

            matches.append(
                SearchMatch(
                    id: "setting:\(pane.bundleID)",
                    item: paneItem,
                    score: finalScore,
                    lexicalScore: chosenLexical,
                    semanticScore: 0,
                    frecencyScore: frecencyScore,
                    matchedRanges: chosenRanges,
                    snippet: chosenSnippet,
                    matchSource: .systemSetting,
                    actionURL: pane.settingsURL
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

    private struct KeywordMatchCandidate {
        let score: Double
        let snippet: String
        let isExact: Bool
        let priority: Int
        let keywordLength: Int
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
        paneItem: IndexedItem,
        normalizedQuery: String,
        directPrepared: FuzzyMatcher.PreparedQuery,
        normalizedPrepared: FuzzyMatcher.PreparedQuery
    ) -> NameMatchCandidate? {
        var best: NameMatchCandidate?

        if let direct = FuzzyMatcher.score(prepared: directPrepared, item: paneItem),
           !direct.matchedRanges.isEmpty
        {
            let boost = direct.isExactOrPrefix ? Self.exactOrPrefixNameBoost : Self.fuzzyNameBoost
            best = NameMatchCandidate(
                score: direct.score + boost,
                matchedRanges: direct.matchedRanges,
                isExactOrPrefix: direct.isExactOrPrefix
            )
        }

        let normalizedDisplay = normalizeForMatching(pane.displayName)
        if normalizedDisplay != pane.displayName.lowercased() {
            let aliasItem = IndexedItem(
                id: paneItem.id,
                path: normalizedDisplay,
                name: normalizedDisplay,
                kind: .systemSetting
            )
            if let alias = FuzzyMatcher.score(prepared: normalizedPrepared, item: aliasItem),
               !alias.matchedRanges.isEmpty
            {
                let boost = alias.isExactOrPrefix ? Self.exactOrPrefixNameBoost : Self.fuzzyNameBoost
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

    private func scoreKeywords(
        pane: SystemSettingPane,
        normalizedQuery: String,
        queryTokens: [String]
    ) -> KeywordMatchCandidate? {
        var best: KeywordMatchCandidate?

        for rawKeyword in pane.keywords {
            let normalizedKeyword = normalizeForMatching(rawKeyword)
            guard !normalizedKeyword.isEmpty else { continue }

            let candidate: KeywordMatchCandidate?
            if normalizedQuery == normalizedKeyword {
                candidate = KeywordMatchCandidate(
                    score: Self.exactKeywordBaseScore + Self.exactKeywordBoost,
                    snippet: rawKeyword,
                    isExact: true,
                    priority: 3,
                    keywordLength: normalizedKeyword.count
                )
            } else if normalizedQuery.count >= Self.minimumPartialKeywordQueryLength {
                let keywordTokens = tokenizeNormalized(normalizedKeyword)
                if normalizedKeyword.hasPrefix(normalizedQuery) {
                    candidate = KeywordMatchCandidate(
                        score: Self.partialKeywordBaseScore + Self.partialKeywordBoost,
                        snippet: rawKeyword,
                        isExact: false,
                        priority: 2,
                        keywordLength: normalizedKeyword.count
                    )
                } else if containsAtWordBoundary(needle: normalizedQuery, in: normalizedKeyword) {
                    candidate = KeywordMatchCandidate(
                        score: Self.partialKeywordBaseScore + Self.partialKeywordBoost,
                        snippet: rawKeyword,
                        isExact: false,
                        priority: 1,
                        keywordLength: normalizedKeyword.count
                    )
                } else if !queryTokens.isEmpty && allQueryTokensMatchKeyword(queryTokens, keywordTokens: keywordTokens) {
                    candidate = KeywordMatchCandidate(
                        score: Self.partialKeywordBaseScore + Self.partialKeywordBoost,
                        snippet: rawKeyword,
                        isExact: false,
                        priority: 0,
                        keywordLength: normalizedKeyword.count
                    )
                } else {
                    candidate = nil
                }
            } else {
                candidate = nil
            }

            guard let candidate else { continue }
            if let current = best {
                if candidate.priority > current.priority
                    || (candidate.priority == current.priority && candidate.score > current.score)
                    || (candidate.priority == current.priority
                        && candidate.score == current.score
                        && candidate.keywordLength < current.keywordLength)
                {
                    best = candidate
                }
            } else {
                best = candidate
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

    private func allQueryTokensMatchKeyword(_ queryTokens: [String], keywordTokens: [String]) -> Bool {
        guard !keywordTokens.isEmpty else { return false }
        for qToken in queryTokens {
            let matched = keywordTokens.contains { kToken in
                if qToken.count < 2 {
                    return kToken == qToken
                }
                return kToken.hasPrefix(qToken)
            }
            if !matched {
                return false
            }
        }
        return true
    }
}

// MARK: - Text Normalization Helpers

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
