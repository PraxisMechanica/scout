import Foundation

public struct SearchConfig: Sendable {
    public let roots: [String]
    public let excludedDirectoryNames: Set<String>
    public let excludedPathPrefixes: [String]
    public let databasePath: String
    public let maxDepth: Int
    public let maxIndexedItems: Int
    public let enableVectorSearch: Bool
    public let skipHiddenDirectories: Bool
    public let enableSystemSettings: Bool

    public init(
        roots: [String],
        excludedDirectoryNames: Set<String>,
        excludedPathPrefixes: [String],
        databasePath: String,
        maxDepth: Int,
        maxIndexedItems: Int,
        enableVectorSearch: Bool,
        skipHiddenDirectories: Bool = true,
        enableSystemSettings: Bool = false
    ) {
        self.roots = roots
        self.excludedDirectoryNames = excludedDirectoryNames
        self.excludedPathPrefixes = excludedPathPrefixes
        self.databasePath = databasePath
        self.maxDepth = maxDepth
        self.maxIndexedItems = maxIndexedItems
        self.enableVectorSearch = enableVectorSearch
        self.skipHiddenDirectories = skipHiddenDirectories
        self.enableSystemSettings = enableSystemSettings
    }

    public static func `default`() -> SearchConfig {
        let fileManager = FileManager.default
        let home = fileManager.homeDirectoryForCurrentUser.path

        var roots = [
            "/Applications",
            "/System/Applications",
        ]

        let optionalApplicationRoots = [
            "/System/Library/CoreServices/Applications",
            "/System/Library/CoreServices/Finder.app/Contents/Applications",
            "/System/Library/CoreServices/Finder.app",
            "\(home)/Applications",
        ]
        for path in optionalApplicationRoots {
            var isDirectory: ObjCBool = false
            if fileManager.fileExists(atPath: path, isDirectory: &isDirectory),
                isDirectory.boolValue
            {
                roots.append(path)
            }
        }

        roots.append(home)

        let excludedDirectoryNames: Set<String> = [
            ".Trash",
            ".git",
            ".hg",
            ".svn",
            "node_modules",
            "target",
            ".build",
            "DerivedData",
            "Pods",
            "venv",
            ".venv",
            "__pycache__",
            ".cache",
            ".npm",
            ".cargo",
            ".rustup",
            ".gradle",
            ".m2",
            ".local",
            ".ollama",
            ".docker",
            ".colima",
            ".orbstack",
            ".nvm",
            ".pyenv",
            ".rbenv",
            ".swiftpm",
        ]

        let excludedPathPrefixes = [
            "\(home)/Library",
        ]

        let databasePath = "\(home)/Library/Application Support/Scout/index.sqlite3"

        return SearchConfig(
            roots: roots,
            excludedDirectoryNames: excludedDirectoryNames,
            excludedPathPrefixes: excludedPathPrefixes,
            databasePath: databasePath,
            maxDepth: 10,
            maxIndexedItems: 250_000,
            enableVectorSearch: true,
            skipHiddenDirectories: true,
            enableSystemSettings: true
        )
    }
}
