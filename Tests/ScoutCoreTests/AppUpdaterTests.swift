import CryptoKit
import Foundation
import Testing
@testable import ScoutCore

private struct MockReleaseFeedClient: ReleaseFeedClient, Sendable {
    let result: Result<ReleaseInfo, Error>

    func fetchLatestRelease() async throws -> ReleaseInfo {
        try result.get()
    }

    func fetchText(from url: URL) async throws -> String {
        throw AppUpdaterError.invalidReleasePayload("Not used in check tests")
    }

    func downloadFile(from url: URL) async throws -> URL {
        throw AppUpdaterError.invalidReleasePayload("Not used in check tests")
    }
}

@Suite("AppUpdater")
struct AppUpdaterTests {
    @Test("Parses and orders strict semantic versions")
    func semanticVersionParsingAndOrdering() {
        let v030 = SemanticVersion(parsing: "v0.3.0")
        let v040 = SemanticVersion(parsing: "0.4.0")
        let v100 = SemanticVersion(parsing: "v1.0.0")

        #expect(v030 == SemanticVersion(major: 0, minor: 3, patch: 0))
        #expect(v040 == SemanticVersion(major: 0, minor: 4, patch: 0))
        #expect(v030! < v040!)
        #expect(v040! < v100!)
        #expect(v040!.tagString == "v0.4.0")
        #expect(SemanticVersion(parsing: "0.4") == nil)
        #expect(SemanticVersion(parsing: "v0.4.0-beta.1") == nil)
        #expect(SemanticVersion(parsing: "vv0.4.0") == nil)
        #expect(SemanticVersion(parsing: "") == nil)
        #expect(SemanticVersion(parsing: "0.4.0+meta") == nil)
    }

    @Test("Parses valid GitHub release JSON and rejects unsafe or non-stable payloads")
    func parseReleaseJSON() throws {
        let validJSON = """
        {
          "tag_name": "v0.4.0",
          "html_url": "https://github.com/PraxisMechanica/scout/releases/tag/v0.4.0",
          "body": "Notes",
          "draft": false,
          "prerelease": false,
          "assets": [
            {
              "name": "Scout-0.4.0-universal.zip",
              "browser_download_url": "https://github.com/PraxisMechanica/scout/releases/download/v0.4.0/Scout-0.4.0-universal.zip"
            },
            {
              "name": "SHA256SUMS.txt",
              "browser_download_url": "https://objects.githubusercontent.com/scout/SHA256SUMS.txt"
            }
          ]
        }
        """.data(using: .utf8)!

        let info = try AppUpdater.parseGitHubReleaseJSON(validJSON)
        #expect(info.version == SemanticVersion(major: 0, minor: 4, patch: 0))
        #expect(info.zipAssetName == "Scout-0.4.0-universal.zip")
        #expect(info.releaseNotes == "Notes")

        let draftJSON = String(data: validJSON, encoding: .utf8)!
            .replacingOccurrences(of: "\"draft\": false", with: "\"draft\": true")
            .data(using: .utf8)!
        #expect(throws: AppUpdaterError.self) {
            _ = try AppUpdater.parseGitHubReleaseJSON(draftJSON)
        }

        let prereleaseJSON = String(data: validJSON, encoding: .utf8)!
            .replacingOccurrences(of: "\"prerelease\": false", with: "\"prerelease\": true")
            .data(using: .utf8)!
        #expect(throws: AppUpdaterError.self) {
            _ = try AppUpdater.parseGitHubReleaseJSON(prereleaseJSON)
        }

        let httpAssetJSON = String(data: validJSON, encoding: .utf8)!
            .replacingOccurrences(of: "https://objects.githubusercontent.com", with: "http://objects.githubusercontent.com")
            .data(using: .utf8)!
        #expect(throws: AppUpdaterError.self) {
            _ = try AppUpdater.parseGitHubReleaseJSON(httpAssetJSON)
        }

        let foreignHostJSON = String(data: validJSON, encoding: .utf8)!
            .replacingOccurrences(of: "https://objects.githubusercontent.com", with: "https://evil.example.com")
            .data(using: .utf8)!
        #expect(throws: AppUpdaterError.self) {
            _ = try AppUpdater.parseGitHubReleaseJSON(foreignHostJSON)
        }
    }

    @Test("Parses SHA256SUMS.txt and verifies file digest")
    func checksumParsingAndVerification() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("scout-sha-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("Scout-0.4.0-universal.zip")
        let payload = Data("scout-release-bytes".utf8)
        try payload.write(to: fileURL)

        let expected = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
        let checksums = """
        # release checksums
        0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef  Scout-0.4.0-universal.dmg
        \(expected)  Scout-0.4.0-universal.zip
        """

        let parsed = AppUpdater.parseExpectedSHA256(from: checksums, assetName: "Scout-0.4.0-universal.zip")
        #expect(parsed == expected)
        #expect(AppUpdater.parseExpectedSHA256(from: checksums, assetName: "Missing.zip") == nil)

        try AppUpdater.verifySHA256(fileURL: fileURL, expectedHex: expected)

        let wrongHex = String(repeating: "a", count: 64)
        #expect(throws: AppUpdaterError.checksumMismatch(expected: wrongHex, actual: expected)) {
            try AppUpdater.verifySHA256(fileURL: fileURL, expectedHex: wrongHex)
        }
    }

    @Test("Parses codesign -dvv output for all signing tiers")
    func parseCodesignOutput() {
        let devID = SigningIdentityInfo.parseCodesignOutput("""
        Executable=/Applications/Scout.app/Contents/MacOS/Scout
        Authority=Developer ID Application: Praxis Mechanica, LLC (ABC123DEF4)
        Authority=Developer ID Certification Authority
        Authority=Apple Root CA
        TeamIdentifier=ABC123DEF4
        """)
        #expect(devID == .developerID(
            teamID: "ABC123DEF4",
            commonName: "Developer ID Application: Praxis Mechanica, LLC (ABC123DEF4)"
        ))
        #expect(devID.preservesPermissionsAcrossUpdates)

        let local = SigningIdentityInfo.parseCodesignOutput("""
        Executable=/Applications/Scout.app/Contents/MacOS/Scout
        Authority=Scout Local Dev
        TeamIdentifier=not set
        """)
        #expect(local == .localCertificate(commonName: "Scout Local Dev"))
        #expect(local.preservesPermissionsAcrossUpdates)

        let adHoc = SigningIdentityInfo.parseCodesignOutput("""
        Executable=/Applications/Scout.app/Contents/MacOS/Scout
        Signature=adhoc
        TeamIdentifier=not set
        """)
        #expect(adHoc == .adHoc)
        #expect(!adHoc.preservesPermissionsAcrossUpdates)

        let unsigned = SigningIdentityInfo.parseCodesignOutput(
            "/tmp/Scout.app: code object is not signed at all"
        )
        #expect(unsigned == .unsigned)
        #expect(!unsigned.preservesPermissionsAcrossUpdates)
    }

    @Test("Enforces signature trust matrix across Developer ID, local cert, and ad-hoc")
    func evaluateSignatureMatrix() {
        let bundleID = AppUpdater.defaultExpectedBundleID
        let devA = SigningIdentityInfo.developerID(teamID: "TEAMAAAAAA", commonName: "Developer ID Application: A")
        let devB = SigningIdentityInfo.developerID(teamID: "TEAMBBBBBB", commonName: "Developer ID Application: B")
        let localDev = SigningIdentityInfo.localCertificate(commonName: "Scout Local Dev")
        let otherLocal = SigningIdentityInfo.localCertificate(commonName: "Other Cert")

        #expect(AppUpdater.evaluateCandidateSignature(installed: devA, candidate: devA, candidateBundleID: bundleID) == .accept)

        if case .reject = AppUpdater.evaluateCandidateSignature(installed: devA, candidate: devB, candidateBundleID: bundleID) {
        } else {
            Issue.record("Expected rejection for mismatched Developer ID team")
        }

        if case .reject = AppUpdater.evaluateCandidateSignature(installed: devA, candidate: .adHoc, candidateBundleID: bundleID) {
        } else {
            Issue.record("Expected rejection for Developer ID downgrade to ad-hoc")
        }

        #expect(AppUpdater.evaluateCandidateSignature(installed: localDev, candidate: devA, candidateBundleID: bundleID) == .accept)
        #expect(AppUpdater.evaluateCandidateSignature(installed: localDev, candidate: localDev, candidateBundleID: bundleID) == .accept)
        #expect(
            AppUpdater.evaluateCandidateSignature(installed: localDev, candidate: .adHoc, candidateBundleID: bundleID)
                == .resignWithLocalCertificate("Scout Local Dev")
        )

        if case .reject = AppUpdater.evaluateCandidateSignature(installed: localDev, candidate: otherLocal, candidateBundleID: bundleID) {
        } else {
            Issue.record("Expected rejection for mismatched local certificate")
        }

        #expect(AppUpdater.evaluateCandidateSignature(installed: .adHoc, candidate: .adHoc, candidateBundleID: bundleID) == .accept)
        #expect(AppUpdater.evaluateCandidateSignature(installed: .unsigned, candidate: devA, candidateBundleID: bundleID) == .accept)

        if case .reject = AppUpdater.evaluateCandidateSignature(installed: .adHoc, candidate: .unsigned, candidateBundleID: bundleID) {
        } else {
            Issue.record("Expected rejection for unsigned candidate")
        }

        if case .reject = AppUpdater.evaluateCandidateSignature(installed: .adHoc, candidate: .adHoc, candidateBundleID: "com.evil.scout") {
        } else {
            Issue.record("Expected rejection for unexpected bundle ID")
        }
    }

    @Test("Checks for updates using mock release feed")
    func checkForUpdatesFlow() async throws {
        let release = ReleaseInfo(
            version: SemanticVersion(major: 0, minor: 4, patch: 0),
            tagName: "v0.4.0",
            htmlURL: URL(string: "https://github.com/PraxisMechanica/scout/releases/tag/v0.4.0")!,
            zipAssetName: "Scout-0.4.0-universal.zip",
            zipAssetURL: URL(string: "https://github.com/PraxisMechanica/scout/releases/download/v0.4.0/Scout-0.4.0-universal.zip")!,
            checksumsURL: URL(string: "https://github.com/PraxisMechanica/scout/releases/download/v0.4.0/SHA256SUMS.txt")!,
            releaseNotes: "Release notes"
        )

        let availableUpdater = AppUpdater(feedClient: MockReleaseFeedClient(result: .success(release)))
        let available = try await availableUpdater.checkForUpdates(
            currentVersion: SemanticVersion(major: 0, minor: 3, patch: 0)
        )
        #expect(available == .available(release))

        let upToDate = try await availableUpdater.checkForUpdates(
            currentVersion: SemanticVersion(major: 0, minor: 4, patch: 0)
        )
        #expect(upToDate == .upToDate(
            current: SemanticVersion(major: 0, minor: 4, patch: 0),
            latest: SemanticVersion(major: 0, minor: 4, patch: 0)
        ))

        let failingUpdater = AppUpdater(feedClient: MockReleaseFeedClient(result: .failure(AppUpdaterError.httpError(statusCode: 503))))
        await #expect(throws: AppUpdaterError.httpError(statusCode: 503)) {
            _ = try await failingUpdater.checkForUpdates(currentVersion: SemanticVersion(major: 0, minor: 3, patch: 0))
        }
    }

    @Test("Atomically replaces a bundle and cleans up sibling staging directory")
    func atomicBundleSwap() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("scout-swap-test-\(UUID().uuidString)", isDirectory: true)
        let installDir = root.appendingPathComponent("install", isDirectory: true)
        let stageParent = root.appendingPathComponent("stage", isDirectory: true)
        let installedApp = installDir.appendingPathComponent("Scout.app", isDirectory: true)
        let stagedApp = stageParent.appendingPathComponent("Scout.app", isDirectory: true)

        try fm.createDirectory(at: installedApp, withIntermediateDirectories: true)
        try fm.createDirectory(at: stagedApp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        try Data("old".utf8).write(to: installedApp.appendingPathComponent("marker.txt"))
        try Data("new".utf8).write(to: stagedApp.appendingPathComponent("marker.txt"))

        try AppUpdater.replaceBundleAtomically(installedAppURL: installedApp, stagedAppURL: stagedApp)

        let updatedMarker = try String(contentsOf: installedApp.appendingPathComponent("marker.txt"), encoding: .utf8)
        #expect(updatedMarker == "new")

        let entries = try fm.contentsOfDirectory(atPath: installDir.path)
        #expect(entries == ["Scout.app"])
    }
}
