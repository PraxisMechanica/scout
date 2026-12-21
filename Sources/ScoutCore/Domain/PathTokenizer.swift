import Foundation

public enum PathTokenizer {
    public static func tokenize(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }

        let chars = Array(text)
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

        let stem: String
        if !cleanExt.isEmpty {
            let suffix = "." + cleanExt
            if name.count > suffix.count && name.lowercased().hasSuffix(suffix) {
                stem = String(name.dropLast(suffix.count))
            } else {
                stem = name
            }
        } else {
            stem = name
        }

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
