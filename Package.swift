// swift-tools-version: 6.0

import Foundation
import PackageDescription

let cltFrameworksPath = "/Library/Developer/CommandLineTools/Library/Developer/Frameworks"
let cltUsrLibPath = "/Library/Developer/CommandLineTools/Library/Developer/usr/lib"
let hasCLTTesting = FileManager.default.fileExists(atPath: "\(cltFrameworksPath)/Testing.framework")

let accelerateFlags: [String] = [
    "-Xcc", "-DACCELERATE_NEW_LAPACK",
    "-Xcc", "-DACCELERATE_LAPACK_ILP64",
]

var testLinkerSettings: [LinkerSetting] = []
if hasCLTTesting {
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
    ]
)
