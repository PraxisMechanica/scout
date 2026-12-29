import Foundation

public enum ItemKind: Int, Codable, Sendable, Hashable {
    case application = 0
    case folder = 1
    case file = 2
    case systemSetting = 3
}

public struct IndexedItem: Sendable, Hashable, Identifiable {
    public let id: Int64
    public let path: String
    public let name: String
    public let lowercaseName: String
    public let lowercasePath: String
    public let parentName: String
    public let ext: String
    public let kind: ItemKind
    public let modifiedAt: Double
    public let size: Int64
    public let charMask: UInt64

    public var stem: String {
        PathTokenizer.filenameStem(name: name, kind: kind, ext: ext)
    }

    public init(
        id: Int64,
        path: String,
        name: String,
        lowercaseName: String,
        lowercasePath: String,
        parentName: String,
        ext: String,
        kind: ItemKind,
        modifiedAt: Double,
        size: Int64,
        charMask: UInt64
    ) {
        self.id = id
        self.path = path
        self.name = name
        self.lowercaseName = lowercaseName
        self.lowercasePath = lowercasePath
        self.parentName = parentName
        self.ext = ext
        self.kind = kind
        self.modifiedAt = modifiedAt
        self.size = size
        self.charMask = charMask
    }

    public init(
        id: Int64 = 0,
        path: String,
        name: String? = nil,
        kind: ItemKind,
        modifiedAt: Double = 0,
        size: Int64 = 0
    ) {
        let (derivedName, parentName) = Self.extractPathComponents(from: path)
        let resolvedName = name ?? derivedName
        let lowercaseName = resolvedName.lowercased()
        let lowercasePath = path.lowercased()
        let ext: String
        if kind == .folder {
            ext = ""
        } else {
            let nameExt = Self.extractExtension(from: resolvedName)
            ext = nameExt.isEmpty ? Self.extractExtension(from: derivedName) : nameExt
        }
        let charMask =
            PathTokenizer.charMask(for: lowercaseName)
            | PathTokenizer.charMask(for: lowercasePath)

        self.init(
            id: id,
            path: path,
            name: resolvedName,
            lowercaseName: lowercaseName,
            lowercasePath: lowercasePath,
            parentName: parentName,
            ext: ext,
            kind: kind,
            modifiedAt: modifiedAt,
            size: size,
            charMask: charMask
        )
    }

    private static func extractPathComponents(from path: String) -> (name: String, parentName: String) {
        guard !path.isEmpty else { return ("", "") }

        var trimmed = path[...]
        while trimmed.count > 1 && trimmed.hasSuffix("/") {
            trimmed = trimmed.dropLast()
        }

        if trimmed == "/" {
            return ("/", "")
        }

        guard let lastSlash = trimmed.lastIndex(of: "/") else {
            return (String(trimmed), "")
        }

        let name = String(trimmed[trimmed.index(after: lastSlash)...])
        var parentSlice = trimmed[..<lastSlash]
        while parentSlice.count > 1 && parentSlice.hasSuffix("/") {
            parentSlice = parentSlice.dropLast()
        }

        if parentSlice.isEmpty || parentSlice == "/" {
            return (name, "")
        }

        if let parentSlash = parentSlice.lastIndex(of: "/") {
            return (name, String(parentSlice[parentSlice.index(after: parentSlash)...]))
        }
        return (name, String(parentSlice))
    }

    private static func extractExtension(from name: String) -> String {
        guard let dotIndex = name.lastIndex(of: "."), dotIndex > name.startIndex else {
            return ""
        }
        let extStart = name.index(after: dotIndex)
        guard extStart < name.endIndex else {
            return ""
        }
        return String(name[extStart...]).lowercased()
    }
}
