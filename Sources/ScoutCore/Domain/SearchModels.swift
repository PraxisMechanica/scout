import Foundation

public enum MatchSource: String, Sendable, Hashable {
    case application
    case filename
    case semanticFilename
    case fileContent
    case systemSetting
}

/// Structured per-phrase and global selection memory for ranking.
public struct FrecencySignal: Sendable, Hashable {
    public let exactPhraseScore: Double
    public let exactPhraseRecency: Double
    public let prefixPhraseScore: Double
    public let globalScore: Double

    public static let zero = FrecencySignal()

    public init(
        exactPhraseScore: Double = 0,
        exactPhraseRecency: Double = 0,
        prefixPhraseScore: Double = 0,
        globalScore: Double = 0
    ) {
        self.exactPhraseScore = exactPhraseScore
        self.exactPhraseRecency = exactPhraseRecency
        self.prefixPhraseScore = prefixPhraseScore
        self.globalScore = globalScore
    }
}

/// Character offsets in `item.name`, half-open `[lowerBound, upperBound)`.
public struct MatchedRange: Sendable, Hashable {
    public let lowerBound: Int
    public let upperBound: Int

    public init(lowerBound: Int, upperBound: Int) {
        self.lowerBound = lowerBound
        self.upperBound = upperBound
    }
}

public struct SearchMatch: Sendable, Identifiable, Hashable {
    public let id: String
    public let item: IndexedItem
    public let score: Double
    public let lexicalScore: Double
    public let semanticScore: Double
    public let frecencyScore: Double
    public let matchedRanges: [MatchedRange]
    public let snippet: String?
    public let matchSource: MatchSource
    public let actionURL: String?

    public init(
        id: String,
        item: IndexedItem,
        score: Double,
        lexicalScore: Double = 0,
        semanticScore: Double = 0,
        frecencyScore: Double = 0,
        matchedRanges: [MatchedRange] = [],
        snippet: String? = nil,
        matchSource: MatchSource,
        actionURL: String? = nil
    ) {
        self.id = id
        self.item = item
        self.score = score
        self.lexicalScore = lexicalScore
        self.semanticScore = semanticScore
        self.frecencyScore = frecencyScore
        self.matchedRanges = matchedRanges
        self.snippet = snippet
        self.matchSource = matchSource
        self.actionURL = actionURL
    }
}

public struct ParsedQuery: Sendable, Hashable {
    public let raw: String
    public let trimmed: String
    public let lowercase: String
    public let tokens: [String]
    public let trigrams: [UInt32]
    public let charMask: UInt64
    public let kindFilter: ItemKind?

    public init(
        raw: String,
        trimmed: String,
        lowercase: String,
        tokens: [String],
        trigrams: [UInt32],
        charMask: UInt64,
        kindFilter: ItemKind?
    ) {
        self.raw = raw
        self.trimmed = trimmed
        self.lowercase = lowercase
        self.tokens = tokens
        self.trigrams = trigrams
        self.charMask = charMask
        self.kindFilter = kindFilter
    }

    public init(_ raw: String) {
        self = Self.parse(raw)
    }

    public static func parse(_ raw: String) -> ParsedQuery {
        let initialTrimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let (kindFilter, effectiveQuery) = Self.extractKindFilter(from: initialTrimmed)
        let trimmed = effectiveQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowercase = trimmed.lowercased()
        let tokens = PathTokenizer.tokenize(trimmed)
        let trigrams = PathTokenizer.trigrams(for: lowercase)
        let charMask = PathTokenizer.charMask(for: lowercase)

        return ParsedQuery(
            raw: raw,
            trimmed: trimmed,
            lowercase: lowercase,
            tokens: tokens,
            trigrams: trigrams,
            charMask: charMask,
            kindFilter: kindFilter
        )
    }

    private static func extractKindFilter(from text: String) -> (ItemKind?, String) {
        let lowered = text.lowercased()
        let prefixes: [(String, ItemKind)] = [
            ("app:", .application),
            ("dir:", .folder),
            ("folder:", .folder),
            ("file:", .file),
            ("settings:", .systemSetting),
            ("setting:", .systemSetting),
            ("pref:", .systemSetting),
        ]

        for (prefix, kind) in prefixes {
            if lowered.hasPrefix(prefix) {
                let start = text.index(text.startIndex, offsetBy: prefix.count)
                return (kind, String(text[start...]))
            }
        }
        return (nil, text)
    }
}

public struct SearchResponse: Sendable {
    public let query: String
    public let matches: [SearchMatch]
    public let elapsedMilliseconds: Double
    public let totalIndexed: Int
    public let vectorIndexed: Int

    public init(
        query: String,
        matches: [SearchMatch],
        elapsedMilliseconds: Double,
        totalIndexed: Int,
        vectorIndexed: Int
    ) {
        self.query = query
        self.matches = matches
        self.elapsedMilliseconds = elapsedMilliseconds
        self.totalIndexed = totalIndexed
        self.vectorIndexed = vectorIndexed
    }
}

public enum IndexStatus: Sendable, Equatable {
    case idle(totalItems: Int, vectorItems: Int)
    case crawling(discovered: Int)
    case embedding(completed: Int, total: Int)
    case watching(totalItems: Int, vectorItems: Int, inaccessibleRoots: [String])
    case failed(String)
}
