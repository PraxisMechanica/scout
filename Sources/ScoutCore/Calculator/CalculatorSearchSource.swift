import Foundation

public struct CalculatorSearchSource: SearchSource, Sendable {
    public let sourceID: String = "calculator"

    public init() {}

    public func search(query: ParsedQuery, limit: Int) async -> [SearchMatch] {
        guard limit > 0, !query.trimmed.isEmpty else { return [] }
        if let kindFilter = query.kindFilter, kindFilter != .calculator {
            return []
        }

        let expression = query.trimmed
        if query.kindFilter != .calculator && !Self.looksLikeMathExpression(expression) {
            return []
        }

        guard let value = Self.evaluate(expression) else { return [] }
        let formatted = Self.format(value)
        let copyValue = Self.formatCopyValue(value)
        let name = "= \(formatted)"
        let lowerName = name.lowercased()
        let path = "calc:\(expression)"
        let lowerPath = path.lowercased()

        let item = IndexedItem(
            id: Self.stableNegativeID(for: path),
            path: path,
            name: name,
            lowercaseName: lowerName,
            lowercasePath: lowerPath,
            parentName: "\(expression) · Press ↩ to copy",
            ext: "",
            kind: .calculator,
            modifiedAt: 0,
            size: 0,
            charMask: PathTokenizer.charMask(for: lowerName)
        )

        let match = SearchMatch(
            id: "calculator:\(expression)",
            item: item,
            score: 980.0,
            lexicalScore: 980.0,
            semanticScore: 0,
            frecencyScore: 0,
            matchedRanges: [],
            snippet: nil,
            matchSource: .calculator,
            actionURL: nil,
            copyValue: copyValue
        )
        return [match]
    }

    // MARK: - Fast Reject

    private static func looksLikeMathExpression(_ text: String) -> Bool {
        var hasDigit = false
        var hasOperator = false
        var hasLetter = false

        for scalar in text.unicodeScalars {
            let v = scalar.value
            if v >= 0x30 && v <= 0x39 {
                hasDigit = true
            } else if v == 0x2B || v == 0x2D || v == 0x2212 // + - −
                || v == 0x2A || v == 0x00D7 // * ×
                || v == 0x2F || v == 0x00F7 // / ÷
                || v == 0x5E || v == 0x25 // ^ %
                || v == 0x28 || v == 0x29 // ( )
            {
                hasOperator = true
            } else if v == 0x20 || v == 0x09 || v == 0x2E || v == 0x2C {
                // whitespace, decimal point, thousands separator
            } else if v == 0x6F || v == 0x4F || v == 0x66 || v == 0x46 {
                // Only 'o'/'f' are allowed (for " of ")
                hasLetter = true
            } else {
                return false
            }
        }

        guard hasDigit else { return false }
        if hasLetter {
            return text.range(of: " of ", options: [.caseInsensitive]) != nil
        }
        return hasOperator
    }

    // MARK: - Safe Pure-Swift Recursive-Descent Evaluator

    private enum Token {
        case number(Double)
        case plus
        case minus
        case multiply
        case divide
        case power
        case percent
        case ofKeyword
        case leftParen
        case rightParen
    }

    private struct EvalValue {
        let value: Double
        let isPercent: Bool
    }

    private static func evaluate(_ expression: String) -> Double? {
        guard let tokens = tokenize(expression), !tokens.isEmpty else {
            return nil
        }
        var parser = Parser(tokens: tokens)
        guard let result = parser.parseExpression(),
              parser.isAtEnd,
              result.value.isFinite
        else {
            return nil
        }
        return result.value == 0 ? 0 : result.value
    }

    private static func tokenize(_ text: String) -> [Token]? {
        let scalars = Array(text.unicodeScalars)
        var tokens: [Token] = []
        tokens.reserveCapacity(16)
        var i = 0
        let count = scalars.count

        while i < count {
            let s = scalars[i]
            let v = s.value

            if s.properties.isWhitespace {
                i += 1
                continue
            }

            if (v >= 0x30 && v <= 0x39) || v == 0x2E {
                guard let (number, nextIndex) = scanNumber(scalars, from: i) else {
                    return nil
                }
                tokens.append(.number(number))
                i = nextIndex
                continue
            }

            switch v {
            case 0x2B: // +
                tokens.append(.plus)
                i += 1
            case 0x2D, 0x2212: // - or −
                tokens.append(.minus)
                i += 1
            case 0x2A, 0x00D7: // * or ×
                tokens.append(.multiply)
                i += 1
            case 0x2F, 0x00F7: // / or ÷
                tokens.append(.divide)
                i += 1
            case 0x5E: // ^
                tokens.append(.power)
                i += 1
            case 0x25: // %
                tokens.append(.percent)
                i += 1
            case 0x28: // (
                tokens.append(.leftParen)
                i += 1
            case 0x29: // )
                tokens.append(.rightParen)
                i += 1
            case 0x6F, 0x4F: // 'o' or 'O' -> "of"
                guard i + 1 < count else { return nil }
                let nextV = scalars[i + 1].value
                guard nextV == 0x66 || nextV == 0x46 else { return nil }
                if i + 2 < count {
                    let afterV = scalars[i + 2].value
                    if (afterV >= 0x41 && afterV <= 0x5A)
                        || (afterV >= 0x61 && afterV <= 0x7A)
                        || (afterV >= 0x30 && afterV <= 0x39)
                    {
                        return nil
                    }
                }
                tokens.append(.ofKeyword)
                i += 2
            default:
                return nil
            }
        }

        return tokens
    }

    private static func scanNumber(_ scalars: [Unicode.Scalar], from start: Int) -> (Double, Int)? {
        var i = start
        let count = scalars.count
        var buffer = ""
        buffer.reserveCapacity(16)
        var hasDigit = false
        var hasDecimal = false

        // Scan integer part, validating comma thousands separators (e.g. 1,200 or 1,234,567).
        var groupDigits = 0
        var sawComma = false
        while i < count {
            let v = scalars[i].value
            if v >= 0x30 && v <= 0x39 {
                buffer.append(Character(scalars[i]))
                hasDigit = true
                groupDigits += 1
                i += 1
            } else if v == 0x2C { // ','
                if !hasDigit || groupDigits == 0 {
                    return nil
                }
                if sawComma && groupDigits != 3 {
                    return nil
                }
                if !sawComma && groupDigits > 3 {
                    return nil
                }
                sawComma = true
                groupDigits = 0
                i += 1
            } else {
                break
            }
        }

        if sawComma && groupDigits != 3 {
            return nil
        }

        // Scan optional fractional part.
        if i < count && scalars[i].value == 0x2E { // '.'
            hasDecimal = true
            buffer.append(".")
            i += 1
            var fracDigits = 0
            while i < count {
                let v = scalars[i].value
                if v >= 0x30 && v <= 0x39 {
                    buffer.append(Character(scalars[i]))
                    hasDigit = true
                    fracDigits += 1
                    i += 1
                } else {
                    break
                }
            }
            if hasDecimal && fracDigits == 0 && !hasDigit {
                return nil
            }
            if fracDigits == 0 && buffer == "." {
                return nil
            }
        }

        // Reject trailing extra dot (e.g. "1.2.3").
        if i < count && scalars[i].value == 0x2E {
            return nil
        }

        guard hasDigit, let value = Double(buffer), value.isFinite else {
            return nil
        }
        return (value, i)
    }

    private struct Parser {
        private static let maxDepth = 64

        let tokens: [Token]
        var index: Int = 0
        var depth: Int = 0

        var isAtEnd: Bool { index >= tokens.count }

        private func peek() -> Token? {
            index < tokens.count ? tokens[index] : nil
        }

        mutating func parseExpression() -> EvalValue? {
            parseAdditive()
        }

        private mutating func parseAdditive() -> EvalValue? {
            guard var left = parseMultiplicative() else { return nil }

            while let token = peek() {
                switch token {
                case .plus:
                    index += 1
                    guard let right = parseMultiplicative() else { return nil }
                    let sum: Double
                    if right.isPercent {
                        sum = left.value + (left.value * right.value)
                    } else {
                        sum = left.value + right.value
                    }
                    guard sum.isFinite else { return nil }
                    left = EvalValue(value: sum, isPercent: false)

                case .minus:
                    index += 1
                    guard let right = parseMultiplicative() else { return nil }
                    let diff: Double
                    if right.isPercent {
                        diff = left.value - (left.value * right.value)
                    } else {
                        diff = left.value - right.value
                    }
                    guard diff.isFinite else { return nil }
                    left = EvalValue(value: diff, isPercent: false)

                default:
                    return left
                }
            }

            return left
        }

        private mutating func parseMultiplicative() -> EvalValue? {
            guard var left = parseUnary() else { return nil }

            while let token = peek() {
                switch token {
                case .multiply:
                    index += 1
                    guard let right = parseUnary() else { return nil }
                    let product = left.value * right.value
                    guard product.isFinite else { return nil }
                    left = EvalValue(value: product, isPercent: false)

                case .ofKeyword:
                    guard left.isPercent else { return nil }
                    index += 1
                    guard let right = parseUnary() else { return nil }
                    let product = left.value * right.value
                    guard product.isFinite else { return nil }
                    left = EvalValue(value: product, isPercent: false)

                case .divide:
                    index += 1
                    guard let right = parseUnary(), right.value != 0 else { return nil }
                    let quotient = left.value / right.value
                    guard quotient.isFinite else { return nil }
                    left = EvalValue(value: quotient, isPercent: false)

                default:
                    return left
                }
            }

            return left
        }

        private mutating func parseUnary() -> EvalValue? {
            guard depth < Self.maxDepth else { return nil }
            if let token = peek() {
                switch token {
                case .plus:
                    index += 1
                    depth += 1
                    defer { depth -= 1 }
                    return parseUnary()
                case .minus:
                    index += 1
                    depth += 1
                    defer { depth -= 1 }
                    guard let operand = parseUnary() else { return nil }
                    let negated = -operand.value
                    guard negated.isFinite else { return nil }
                    return EvalValue(value: negated, isPercent: operand.isPercent)
                default:
                    break
                }
            }
            return parsePower()
        }

        private mutating func parsePower() -> EvalValue? {
            guard var base = parsePostfix() else { return nil }

            if case .power = peek() {
                index += 1
                depth += 1
                defer { depth -= 1 }
                guard depth <= Self.maxDepth, let exponent = parseUnary() else { return nil }
                let powered = pow(base.value, exponent.value)
                guard powered.isFinite else { return nil }
                base = EvalValue(value: powered, isPercent: false)
            }

            return base
        }

        private mutating func parsePostfix() -> EvalValue? {
            guard var base = parsePrimary() else { return nil }

            while case .percent = peek() {
                index += 1
                let scaled = base.value / 100.0
                guard scaled.isFinite else { return nil }
                base = EvalValue(value: scaled, isPercent: true)
            }

            return base
        }

        private mutating func parsePrimary() -> EvalValue? {
            guard depth < Self.maxDepth, let token = peek() else { return nil }

            switch token {
            case .number(let value):
                index += 1
                return EvalValue(value: value, isPercent: false)

            case .leftParen:
                index += 1
                depth += 1
                defer { depth -= 1 }
                guard let inner = parseExpression() else { return nil }
                guard case .rightParen = peek() else { return nil }
                index += 1
                return EvalValue(value: inner.value, isPercent: inner.isPercent)

            default:
                return nil
            }
        }
    }

    // MARK: - Formatting

    private static func format(_ value: Double) -> String {
        let normalized = value == 0 ? 0 : value
        let absValue = abs(normalized)

        if absValue > 0 && (absValue < 1e-6 || absValue >= 1e15) {
            return String(format: "%.6g", locale: Locale(identifier: "en_US_POSIX"), normalized)
        }

        let formatted = String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), normalized)
        return trimTrailingZeros(formatted)
    }

    private static func formatCopyValue(_ value: Double) -> String {
        format(value)
    }

    private static func trimTrailingZeros(_ numericString: String) -> String {
        guard numericString.contains(".") else { return numericString }
        var end = numericString.endIndex
        while end > numericString.startIndex {
            let prev = numericString.index(before: end)
            if numericString[prev] == "0" {
                end = prev
            } else {
                break
            }
        }
        if end > numericString.startIndex {
            let prev = numericString.index(before: end)
            if numericString[prev] == "." {
                end = prev
            }
        }
        let trimmed = String(numericString[..<end])
        return trimmed == "-0" ? "0" : trimmed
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
