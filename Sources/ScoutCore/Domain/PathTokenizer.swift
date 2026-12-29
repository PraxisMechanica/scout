import Foundation

public enum PathTokenizer {
    public struct CharacterTrigram: Hashable, Sendable {
        public let a: Character
        public let b: Character
        public let c: Character

        public init(_ a: Character, _ b: Character, _ c: Character) {
            self.a = a
            self.b = b
            self.c = c
        }
    }

    public static func normalizeForStemMatch(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        if text.utf8.allSatisfy({ $0 < 0x80 && !($0 >= 0x41 && $0 <= 0x5A) }) { return text }
        let nfc = text.precomposedStringWithCanonicalMapping.lowercased()
        guard nfc.unicodeScalars.contains(where: isUnicodeDash) else { return nfc }
        var result = String()
        result.reserveCapacity(nfc.utf8.count)
        for scalar in nfc.unicodeScalars {
            result.unicodeScalars.append(isUnicodeDash(scalar) ? "-" : scalar)
        }
        return result
    }

    public static func splitStemComponents(_ normalizedStem: String) -> [String] {
        guard !normalizedStem.isEmpty else { return [] }
        var components: [String] = []
        var tokenStart: String.UnicodeScalarView.Index?
        let scalars = normalizedStem.unicodeScalars
        var index = scalars.startIndex
        while index < scalars.endIndex {
            let s = scalars[index]
            let isComp = s.properties.isAlphabetic || s.properties.numericType != nil || s.properties.generalCategory == .nonspacingMark
            if isComp {
                if tokenStart == nil { tokenStart = index }
            } else if let start = tokenStart {
                components.append(String(scalars[start..<index]))
                tokenStart = nil
            }
            index = scalars.index(after: index)
        }
        if let start = tokenStart { components.append(String(scalars[start...])) }
        return components
    }

    public static func filenameStem(name: String, ext: String) -> String {
        guard !name.isEmpty else { return "" }
        var trimmed = name[...]
        while trimmed.hasSuffix("/") { trimmed = trimmed.dropLast() }
        guard !trimmed.isEmpty else { return name }
        let base = trimmed.split(separator: "/", omittingEmptySubsequences: false).last ?? trimmed
        var cleanExt = ext[...]
        while cleanExt.hasPrefix(".") { cleanExt = cleanExt.dropFirst() }
        let lowerExt = cleanExt.lowercased()
        if !lowerExt.isEmpty, let dot = base.lastIndex(of: "."), dot > base.startIndex {
            let tail = base[base.index(after: dot)...]
            if !tail.isEmpty && tail.lowercased() == lowerExt {
                return String(base[..<dot])
            }
        }
        return String(base)
    }

    public static func filenameStem(name: String, kind: ItemKind, ext: String) -> String {
        kind == .folder ? name : filenameStem(name: name, ext: ext)
    }

    public static func hasAlphabeticWordToken(_ text: String, minLength: Int = 3) -> Bool {
        let required = max(1, minLength)
        var run = 0, eaRun = 0
        for scalar in text.precomposedStringWithCanonicalMapping.unicodeScalars {
            if isSemanticAlphabeticScalar(scalar) {
                run += 1
                if run >= required { return true }
                eaRun = isEastAsianWordScalar(scalar) ? eaRun + 1 : 0
                if eaRun >= 2 { return true }
            } else {
                run = 0; eaRun = 0
            }
        }
        return false
    }

    public static func characterTrigrams(for normalizedLower: String) -> Set<CharacterTrigram> {
        let chars = Array(normalizedLower)
        guard chars.count >= 3 else { return [] }
        return Set((0...(chars.count - 3)).map { CharacterTrigram(chars[$0], chars[$0 + 1], chars[$0 + 2]) })
    }

    public static func sharesCharacterNgram(query: String, name: String) -> Bool {
        let rawTerms = normalizeForStemMatch(query).split(whereSeparator: \.isWhitespace)
        let normalizedName = normalizeForStemMatch(name)
        let nameChars = Array(normalizedName)
        guard !rawTerms.isEmpty, !nameChars.isEmpty else { return false }
        let nameComponents = splitStemComponents(normalizedName)
        lazy var nameTrigrams = characterTrigrams(for: normalizedName)
        for rawTerm in rawTerms {
            let term = String(rawTerm)
            if term.unicodeScalars.contains(where: { $0.properties.numericType != nil }) {
                let termComponents = splitStemComponents(term)
                if !termComponents.isEmpty && containsContiguous(termComponents, in: nameComponents) { return true }
                continue
            }
            let termChars = Array(term)
            if termChars.count >= 3 {
                if nameChars.count >= 3 && characterTrigrams(for: term).contains(where: nameTrigrams.contains) { return true }
            } else if termChars.count == 2 {
                if nameChars.count >= 2 && (0...(nameChars.count - 2)).contains(where: { nameChars[$0] == termChars[0] && nameChars[$0 + 1] == termChars[1] }) { return true }
            } else if let ch = termChars.first {
                if ch.unicodeScalars.contains(where: isEastAsianWordScalar) ? nameChars.contains(ch) : nameComponents.contains(term) { return true }
            }
        }
        return false
    }

    static func containsContiguous(_ needle: [String], in haystack: [String]) -> Bool {
        guard !needle.isEmpty, needle.count <= haystack.count else { return false }
        return (0...(haystack.count - needle.count)).contains { start in
            needle.indices.allSatisfy { haystack[start + $0] == needle[$0] }
        }
    }

    private static func isUnicodeDash(_ s: Unicode.Scalar) -> Bool {
        (0x2010...0x2015).contains(s.value) || s.value == 0x2212 || s.value == 0xFE63 || s.value == 0xFF0D
    }

    static func isSemanticAlphabeticScalar(_ s: Unicode.Scalar) -> Bool {
        s.properties.isAlphabetic && !((0x3099...0x309C).contains(s.value) || s.value == 0xFF9E || s.value == 0xFF9F)
    }

    static func isEastAsianWordScalar(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x3040...0x3098, 0x30A0...0x30FA, 0x30FC...0x30FF, 0x3400...0x4DBF,
             0x4E00...0x9FFF, 0xF900...0xFAFF, 0x1100...0x11FF, 0x3130...0x318F,
             0xAC00...0xD7AF, 0xFF66...0xFF9D, 0x20000...0x2CEAF:
            return true
        default:
            return false
        }
    }

    public static func tokenize(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }

        let normalized = text.precomposedStringWithCanonicalMapping
        let chars = Array(normalized)
        var tokens: [String] = []
        var tokenStart: Int?

        func flush(upTo end: Int) {
            guard let start = tokenStart, start < end else {
                tokenStart = nil
                return
            }
            let token = String(chars[start..<end]).lowercased()
            if !token.isEmpty {
                tokens.append(token)
            }
            tokenStart = nil
        }

        for i in chars.indices {
            let curr = chars[i]
            let isLetter = curr.isLetter
            let isNumber = curr.isNumber

            guard isLetter || isNumber else {
                flush(upTo: i)
                continue
            }

            guard tokenStart != nil else {
                tokenStart = i
                continue
            }

            let prev = chars[i - 1]
            let next: Character? = (i + 1 < chars.count) ? chars[i + 1] : nil

            let shouldSplit: Bool
            if (prev.isLetter && isNumber) || (prev.isNumber && isLetter) {
                shouldSplit = true
            } else if prev.isLowercase && curr.isUppercase {
                shouldSplit = true
            } else if prev.isUppercase && curr.isUppercase && (next?.isLowercase == true) {
                shouldSplit = true
            } else {
                shouldSplit = false
            }

            if shouldSplit {
                flush(upTo: i)
                tokenStart = i
            }
        }

        flush(upTo: chars.count)
        return tokens
    }

    public static func charMask(for lowercase: String) -> UInt64 {
        var mask: UInt64 = 0
        for scalar in lowercase.unicodeScalars {
            let value = scalar.value
            if value >= 0x61 && value <= 0x7A {
                // ASCII 'a'...'z' -> bits 0...25
                mask |= UInt64(1) << UInt64(value - 0x61)
            } else if value >= 0x41 && value <= 0x5A {
                // Fold ASCII 'A'...'Z' defensively -> bits 0...25
                mask |= UInt64(1) << UInt64(value - 0x41)
            } else if value >= 0x30 && value <= 0x39 {
                // ASCII '0'...'9' -> bits 26...35
                mask |= UInt64(1) << UInt64(26 + (value - 0x30))
            } else {
                switch value {
                case 0x5F: // '_'
                    mask |= UInt64(1) << 36
                case 0x2D: // '-'
                    mask |= UInt64(1) << 37
                case 0x2E: // '.'
                    mask |= UInt64(1) << 38
                case 0x2F: // '/'
                    mask |= UInt64(1) << 39
                default:
                    if value >= 0x80
                        && (scalar.properties.isAlphabetic
                            || scalar.properties.generalCategory == .nonspacingMark)
                    {
                        mask |= UInt64(1) << 63
                    }
                }
            }
        }
        return mask
    }

    public static func trigrams(for lowercase: String) -> [UInt32] {
        let bytes = Array(lowercase.utf8)
        guard bytes.count >= 3 else { return [] }

        var result: [UInt32] = []
        result.reserveCapacity(bytes.count - 2)
        var seen: Set<UInt32> = []
        seen.reserveCapacity(bytes.count - 2)

        @inline(__always)
        func foldASCII(_ byte: UInt8) -> UInt32 {
            if byte >= 0x41 && byte <= 0x5A {
                return UInt32(byte | 0x20)
            }
            return UInt32(byte)
        }

        for i in 0...(bytes.count - 3) {
            let key =
                (foldASCII(bytes[i]) << 16)
                | (foldASCII(bytes[i + 1]) << 8)
                | foldASCII(bytes[i + 2])
            if seen.insert(key).inserted {
                result.append(key)
            }
        }

        return result
    }

    public static func filenameWeightedTerms(
        name: String,
        parentName: String,
        ext: String
    ) -> [(term: String, weight: Float)] {
        var normalizedExt = ext[...]
        while normalizedExt.hasPrefix(".") {
            normalizedExt = normalizedExt.dropFirst()
        }
        let cleanExt = String(normalizedExt).lowercased()
        let stem = filenameStem(name: name, ext: cleanExt)

        var weighted: [(term: String, weight: Float)] = []
        for token in tokenize(stem) {
            weighted.append((term: token, weight: 1.0))
        }
        for token in tokenize(parentName) {
            weighted.append((term: token, weight: 0.35))
        }
        if !cleanExt.isEmpty && cleanExt != "app" {
            weighted.append((term: cleanExt, weight: 0.25))
        }
        return weighted
    }
}
