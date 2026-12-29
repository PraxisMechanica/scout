// swift-tools-version: 6.0

import Foundation
import PackageDescription

let cltFrameworksPath = "/Library/Developer/CommandLineTools/Library/Developer/Frameworks"
let cltUsrLibPath = "/Library/Developer/CommandLineTools/Library/Developer/usr/lib"
let hasCLTTesting = FileManager.default.fileExists(atPath: "\(cltFrameworksPath)/Testing.framework")
let hasXcodeApp = FileManager.default.fileExists(atPath: "/Applications/Xcode.app")
let useCLTTesting: Bool
switch ProcessInfo.processInfo.environment["SCOUT_USE_CLT_TESTING"] {
case "0":
    useCLTTesting = false
case "1":
    useCLTTesting = true
default:
    useCLTTesting = hasCLTTesting && !hasXcodeApp
}

let accelerateFlags: [String] = [
    "-Xcc", "-DACCELERATE_NEW_LAPACK",
    "-Xcc", "-DACCELERATE_LAPACK_ILP64",
]

var testLinkerSettings: [LinkerSetting] = []
if useCLTTesting {
    testLinkerSettings.append(
        .unsafeFlags([
            "-F", cltFrameworksPath,
            "-Xlinker", "-rpath", "-Xlinker", cltFrameworksPath,
            "-Xlinker", "-rpath", "-Xlinker", cltUsrLibPath,
        ])
    )
}

let package = Package(
    name: "Scout",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "ScoutCore",
            targets: ["ScoutCore"]
        ),
        .executable(
            name: "Scout",
            targets: ["ScoutApp"]
        ),
    ],
    targets: [
        .target(
            name: "ScoutCore",
            swiftSettings: [
                .unsafeFlags(accelerateFlags),
            ],
            linkerSettings: [
                .linkedFramework("Accelerate"),
                .linkedFramework("NaturalLanguage"),
                .linkedFramework("CoreServices"),
                .linkedFramework("IOKit"),
                .linkedLibrary("sqlite3"),
            ]
        ),
        .executableTarget(
            name: "ScoutApp",
            dependencies: ["ScoutCore"]
        ),
        .testTarget(
            name: "ScoutCoreTests",
            dependencies: ["ScoutCore"],
            swiftSettings: [
                .unsafeFlags(accelerateFlags),
            ],
            linkerSettings: testLinkerSettings
        ),
        .testTarget(
            name: "ScoutAppTests",
            dependencies: ["ScoutApp", "ScoutCore"],
            swiftSettings: [
                .unsafeFlags(accelerateFlags),
            ],
            linkerSettings: testLinkerSettings
        ),
    ]
)
