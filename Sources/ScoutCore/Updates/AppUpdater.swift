import CryptoKit
import Foundation

public struct SemanticVersion: Comparable, Sendable, Equatable, Hashable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init(major: Int, minor: Int, patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    public init?(parsing raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let withoutPrefix: Substring
        if trimmed.hasPrefix("v") {
            withoutPrefix = trimmed.dropFirst()
        } else {
            withoutPrefix = trimmed[...]
        }

        let parts = withoutPrefix.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }

        var parsed: [Int] = []
        parsed.reserveCapacity(3)
        for part in parts {
            guard !part.isEmpty, part.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let value = Int(part), value >= 0
            else {
                return nil
            }
            parsed.append(value)
        }

        self.init(major: parsed[0], minor: parsed[1], patch: parsed[2])
    }

    public var description: String {
        "\(major).\(minor).\(patch)"
    }

    public var tagString: String {
        "v\(description)"
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }
}

public struct ReleaseInfo: Sendable, Equatable {
    public let version: SemanticVersion
    public let tagName: String
    public let htmlURL: URL
    public let zipAssetName: String
    public let zipAssetURL: URL
    public let checksumsURL: URL
    public let releaseNotes: String

    public init(
        version: SemanticVersion,
        tagName: String,
        htmlURL: URL,
        zipAssetName: String,
        zipAssetURL: URL,
        checksumsURL: URL,
        releaseNotes: String
    ) {
        self.version = version
        self.tagName = tagName
        self.htmlURL = htmlURL
        self.zipAssetName = zipAssetName
        self.zipAssetURL = zipAssetURL
        self.checksumsURL = checksumsURL
        self.releaseNotes = releaseNotes
    }
}

public enum SigningIdentityInfo: Sendable, Equatable {
    case developerID(teamID: String, commonName: String)
    case localCertificate(commonName: String)
    case adHoc
    case unsigned

    public var preservesPermissionsAcrossUpdates: Bool {
        switch self {
        case .developerID, .localCertificate:
            true
        case .adHoc, .unsigned:
            false
        }
    }

    public var displayLabel: String {
        switch self {
        case .developerID:
            "Signed (Developer ID)"
        case .localCertificate(let commonName):
            "Signed (\(commonName))"
        case .adHoc:
            "Ad-hoc signed — rebuilds reset permissions"
        case .unsigned:
            "Unsigned — rebuilds reset permissions"
        }
    }

    public static func parseCodesignOutput(_ output: String) -> SigningIdentityInfo {
        var authorities: [String] = []
        var teamID: String?
        var signatureKind: String?

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("Authority=") {
                let value = String(line.dropFirst("Authority=".count)).trimmingCharacters(in: .whitespaces)
                if !value.isEmpty {
                    authorities.append(value)
                }
            } else if line.hasPrefix("TeamIdentifier=") {
                let value = String(line.dropFirst("TeamIdentifier=".count)).trimmingCharacters(in: .whitespaces)
                if !value.isEmpty && value.lowercased() != "not set" {
                    teamID = value
                }
            } else if line.hasPrefix("Signature=") {
                let value = String(line.dropFirst("Signature=".count)).trimmingCharacters(in: .whitespaces)
                if !value.isEmpty {
                    signatureKind = value
                }
            }
        }

        if let leafAuthority = authorities.first {
            if let teamID,
               authorities.contains(where: { $0.hasPrefix("Developer ID Application:") })
            {
                return .developerID(teamID: teamID, commonName: leafAuthority)
            }
            return .localCertificate(commonName: leafAuthority)
        }

        if signatureKind?.lowercased() == "adhoc" {
            return .adHoc
        }

        return .unsigned
    }
}

public enum SignatureDecision: Sendable, Equatable {
    case accept
    case resignWithLocalCertificate(String)
    case reject(String)
}

public enum UpdateCheckResult: Sendable, Equatable {
    case upToDate(current: SemanticVersion, latest: SemanticVersion)
    case available(ReleaseInfo)
}

public enum UpdateInstallStage: Sendable, Equatable {
    case downloading
    case verifying
    case installing
    case relaunching
}

public enum AppUpdaterError: Error, LocalizedError, Sendable, Equatable {
    case invalidReleasePayload(String)
    case disallowedURL(String)
    case httpError(statusCode: Int)
    case checksumMissing(assetName: String)
    case checksumMismatch(expected: String, actual: String)
    case notBundledApp
    case installLocationNotWritable(String)
    case extractionFailed(String)
    case invalidBundle(String)
    case signatureVerificationFailed(String)
    case signatureRejected(String)
    case resignFailed(String)
    case installFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidReleasePayload(let detail):
            "Invalid release metadata: \(detail)"
        case .disallowedURL(let detail):
            "Blocked untrusted download URL: \(detail)"
        case .httpError(let statusCode):
            "GitHub request failed with HTTP \(statusCode)."
        case .checksumMissing(let assetName):
            "Checksum missing for \(assetName) in SHA256SUMS.txt."
        case .checksumMismatch(let expected, let actual):
            "SHA-256 verification failed (expected \(expected.prefix(12))…, got \(actual.prefix(12))…)."
        case .notBundledApp:
            "In-place updates require running Scout from a .app bundle."
        case .installLocationNotWritable(let path):
            "Install folder is not writable: \(path)"
        case .extractionFailed(let detail):
            "Could not extract update archive: \(detail)"
        case .invalidBundle(let detail):
            "Invalid update bundle: \(detail)"
        case .signatureVerificationFailed(let detail):
            "Code signature verification failed: \(detail)"
        case .signatureRejected(let reason):
            "Update rejected: \(reason)"
        case .resignFailed(let detail):
            "Could not re-sign update with local certificate: \(detail)"
        case .installFailed(let detail):
            "Could not replace Scout.app: \(detail)"
        }
    }
}

public protocol ReleaseFeedClient: Sendable {
    func fetchLatestRelease() async throws -> ReleaseInfo
    func fetchText(from url: URL) async throws -> String
    func downloadFile(from url: URL) async throws -> URL
}

public protocol AppBundleUpdater: Sendable {
    func install(
        zipURL: URL,
        expectedVersion: SemanticVersion,
        installedAppURL: URL,
        relaunch: Bool,
        onRequestTerminate: (@MainActor @Sendable () -> Void)?
    ) async throws
}

public struct AppUpdater: Sendable {
    public static let defaultExpectedBundleID = "com.praxismechanica.scout"
    public static let latestReleaseURL = URL(string: "https://api.github.com/repos/PraxisMechanica/scout/releases/latest")!
    public static let allowedGitHubHosts: Set<String> = [
        "github.com",
        "api.github.com",
        "objects.githubusercontent.com",
        "release-assets.githubusercontent.com",
        "uploads.github.com",
    ]

    public let feedClient: any ReleaseFeedClient
    public let bundleUpdater: any AppBundleUpdater

    public init(
        currentVersion: SemanticVersion = SemanticVersion(major: 0, minor: 1, patch: 0),
        feedClient: (any ReleaseFeedClient)? = nil,
        bundleUpdater: (any AppBundleUpdater)? = nil
    ) {
        self.feedClient = feedClient ?? GitHubReleaseFeedClient(currentVersion: currentVersion)
        self.bundleUpdater = bundleUpdater ?? LocalAppBundleUpdater()
    }

    public func checkForUpdates(currentVersion: SemanticVersion) async throws -> UpdateCheckResult {
        let latest = try await feedClient.fetchLatestRelease()
        if latest.version > currentVersion {
            return .available(latest)
        }
        return .upToDate(current: currentVersion, latest: latest.version)
    }

    public func downloadAndInstall(
        release: ReleaseInfo,
        installedAppURL: URL,
        onStageChange: (@MainActor @Sendable (UpdateInstallStage) -> Void)? = nil,
        onRequestTerminate: (@MainActor @Sendable () -> Void)? = nil
    ) async throws {
        await onStageChange?(.downloading)
        let checksumsText = try await feedClient.fetchText(from: release.checksumsURL)
        try Task.checkCancellation()
        guard let expectedSHA = Self.parseExpectedSHA256(from: checksumsText, assetName: release.zipAssetName) else {
            throw AppUpdaterError.checksumMissing(assetName: release.zipAssetName)
        }

        let downloadedZipURL = try await feedClient.downloadFile(from: release.zipAssetURL)
        defer {
            try? FileManager.default.removeItem(at: downloadedZipURL)
        }
        try Task.checkCancellation()

        await onStageChange?(.verifying)
        try Self.verifySHA256(fileURL: downloadedZipURL, expectedHex: expectedSHA)
        try Task.checkCancellation()

        await onStageChange?(.installing)
        try await bundleUpdater.install(
            zipURL: downloadedZipURL,
            expectedVersion: release.version,
            installedAppURL: installedAppURL,
            relaunch: true,
            onRequestTerminate: {
                onStageChange?(.relaunching)
                onRequestTerminate?()
            }
        )
    }

    // MARK: - Pure Validation & Parsing Helpers

    public static func isAllowedGitHubHTTPSURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              allowedGitHubHosts.contains(host)
        else {
            return false
        }
        return true
    }

    public static func evaluateCandidateSignature(
        installed: SigningIdentityInfo,
        candidate: SigningIdentityInfo,
        candidateBundleID: String,
        expectedBundleID: String = defaultExpectedBundleID
    ) -> SignatureDecision {
        guard candidateBundleID == expectedBundleID else {
            return .reject("Unexpected bundle identifier '\(candidateBundleID)'.")
        }

        switch (installed, candidate) {
        case (.developerID(let installedTeam, _), .developerID(let candidateTeam, _)):
            if installedTeam == candidateTeam {
                return .accept
            }
            return .reject("Developer ID team mismatch (\(candidateTeam) != \(installedTeam)).")

        case (.developerID, _):
            return .reject("Refusing to downgrade from Developer ID to \(candidate.displayLabel).")

        case (.localCertificate, .developerID):
            return .accept

        case (.localCertificate(let installedCert), .localCertificate(let candidateCert)):
            if installedCert == candidateCert {
                return .accept
            }
            return .reject("Local signing certificate mismatch (\(candidateCert) != \(installedCert)).")

        case (.localCertificate(let installedCert), .adHoc):
            return .resignWithLocalCertificate(installedCert)

        case (.localCertificate, .unsigned):
            return .reject("Update bundle is unsigned.")

        case (.adHoc, .developerID),
             (.adHoc, .localCertificate),
             (.adHoc, .adHoc),
             (.unsigned, .developerID),
             (.unsigned, .localCertificate),
             (.unsigned, .adHoc):
            return .accept

        case (.adHoc, .unsigned),
             (.unsigned, .unsigned):
            return .reject("Update bundle is unsigned.")
        }
    }

    public static func parseGitHubReleaseJSON(_ data: Data) throws -> ReleaseInfo {
        let payload: GitHubReleasePayload
        do {
            payload = try JSONDecoder().decode(GitHubReleasePayload.self, from: data)
        } catch {
            throw AppUpdaterError.invalidReleasePayload(error.localizedDescription)
        }

        if payload.draft {
            throw AppUpdaterError.invalidReleasePayload("Draft releases are ignored.")
        }
        if payload.prerelease {
            throw AppUpdaterError.invalidReleasePayload("Prerelease versions are ignored.")
        }

        guard let version = SemanticVersion(parsing: payload.tagName) else {
            throw AppUpdaterError.invalidReleasePayload("Invalid semantic version tag '\(payload.tagName)'.")
        }

        guard let htmlURL = URL(string: payload.htmlURL), isAllowedGitHubHTTPSURL(htmlURL) else {
            throw AppUpdaterError.disallowedURL(payload.htmlURL)
        }

        let preferredZipName = "Scout-\(version.description)-universal.zip"
        let zipAsset: GitHubReleaseAsset?
        if let exact = payload.assets.first(where: { $0.name == preferredZipName }) {
            zipAsset = exact
        } else {
            let matches = payload.assets.filter { $0.name.hasPrefix("Scout-") && $0.name.hasSuffix(".zip") }
            zipAsset = matches.count == 1 ? matches[0] : nil
        }

        guard let zipAsset else {
            throw AppUpdaterError.invalidReleasePayload("No unique Scout ZIP asset found.")
        }

        guard let zipURL = URL(string: zipAsset.browserDownloadURL), isAllowedGitHubHTTPSURL(zipURL) else {
            throw AppUpdaterError.disallowedURL(zipAsset.browserDownloadURL)
        }

        guard let checksumsAsset = payload.assets.first(where: { $0.name == "SHA256SUMS.txt" }) else {
            throw AppUpdaterError.invalidReleasePayload("Missing SHA256SUMS.txt asset.")
        }

        guard let checksumsURL = URL(string: checksumsAsset.browserDownloadURL), isAllowedGitHubHTTPSURL(checksumsURL) else {
            throw AppUpdaterError.disallowedURL(checksumsAsset.browserDownloadURL)
        }

        return ReleaseInfo(
            version: version,
            tagName: payload.tagName,
            htmlURL: htmlURL,
            zipAssetName: zipAsset.name,
            zipAssetURL: zipURL,
            checksumsURL: checksumsURL,
            releaseNotes: payload.body ?? ""
        )
    }

    public static func parseExpectedSHA256(from checksumsText: String, assetName: String) -> String? {
        for rawLine in checksumsText.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }

            let fields = line.split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == "\t" })
            guard fields.count == 2 else { continue }

            let digest = String(fields[0]).lowercased()
            guard isValidSHA256Hex(digest) else { continue }

            var filePart = fields[1].trimmingCharacters(in: .whitespaces)
            if filePart.hasPrefix("*") {
                filePart.removeFirst()
            }
            if filePart.hasPrefix("./") {
                filePart.removeFirst(2)
            }

            if filePart == assetName {
                return digest
            }
        }
        return nil
    }

    public static func sha256Hex(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }

        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public static func verifySHA256(fileURL: URL, expectedHex: String) throws {
        let normalizedExpected = expectedHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard isValidSHA256Hex(normalizedExpected) else {
            throw AppUpdaterError.checksumMismatch(expected: normalizedExpected, actual: "")
        }

        let actual = try sha256Hex(of: fileURL)
        guard actual == normalizedExpected else {
            throw AppUpdaterError.checksumMismatch(expected: normalizedExpected, actual: actual)
        }
    }

    public static func inspectBundleSignature(at bundleURL: URL) -> SigningIdentityInfo {
        let result = runProcess("/usr/bin/codesign", arguments: ["-dvv", bundleURL.path])
        let combined = [result.stderr, result.stdout].joined(separator: "\n")
        return SigningIdentityInfo.parseCodesignOutput(combined)
    }

    public static func replaceBundleAtomically(installedAppURL: URL, stagedAppURL: URL) throws {
        let fm = FileManager.default
        let parentURL = installedAppURL.deletingLastPathComponent()
        let tempContainer = parentURL.appendingPathComponent(".scout-update-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempContainer, withIntermediateDirectories: false)
        defer {
            try? fm.removeItem(at: tempContainer)
        }

        let siblingStageURL = tempContainer.appendingPathComponent(installedAppURL.lastPathComponent, isDirectory: true)
        let dittoResult = runProcess("/usr/bin/ditto", arguments: [stagedAppURL.path, siblingStageURL.path])
        guard dittoResult.exitCode == 0 else {
            throw AppUpdaterError.installFailed(dittoResult.stderr.isEmpty ? "ditto failed" : dittoResult.stderr)
        }

        if fm.fileExists(atPath: installedAppURL.path) {
            _ = try fm.replaceItemAt(
                installedAppURL,
                withItemAt: siblingStageURL,
                backupItemName: nil,
                options: [.usingNewMetadataOnly]
            )
        } else {
            try fm.moveItem(at: siblingStageURL, to: installedAppURL)
        }
    }

    private static func isValidSHA256Hex(_ string: String) -> Bool {
        string.count == 64 && string.allSatisfy { ch in
            ch.isASCII && (ch.isNumber || ("a"..."f").contains(ch) || ("A"..."F").contains(ch))
        }
    }

    fileprivate struct ProcessResult: Sendable {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    fileprivate static func runProcess(_ executablePath: String, arguments: [String]) -> ProcessResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        do {
            try process.run()
            let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return ProcessResult(
                exitCode: process.terminationStatus,
                stdout: String(data: stdoutData, encoding: .utf8) ?? "",
                stderr: String(data: stderrData, encoding: .utf8) ?? ""
            )
        } catch {
            return ProcessResult(exitCode: -1, stdout: "", stderr: error.localizedDescription)
        }
    }
}

// MARK: - GitHub JSON Models

private struct GitHubReleasePayload: Decodable {
    let tagName: String
    let htmlURL: String
    let body: String?
    let draft: Bool
    let prerelease: Bool
    let assets: [GitHubReleaseAsset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case htmlURL = "html_url"
        case body
        case draft
        case prerelease
        case assets
    }
}

private struct GitHubReleaseAsset: Decodable {
    let name: String
    let browserDownloadURL: String

    enum CodingKeys: String, CodingKey {
        case name
        case browserDownloadURL = "browser_download_url"
    }
}

// MARK: - Live Implementations

public final class GitHubReleaseFeedClient: ReleaseFeedClient, Sendable {
    private let session: URLSession
    private let userAgent: String
    private let redirectDelegate = RedirectValidatingDelegate()

    public init(currentVersion: SemanticVersion, session: URLSession? = nil) {
        self.userAgent = "Scout/\(currentVersion.description)"
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 30
            config.timeoutIntervalForResource = 300
            self.session = URLSession(configuration: config)
        }
    }

    public func fetchLatestRelease() async throws -> ReleaseInfo {
        let data = try await fetchData(from: AppUpdater.latestReleaseURL)
        return try AppUpdater.parseGitHubReleaseJSON(data)
    }

    public func fetchText(from url: URL) async throws -> String {
        let data = try await fetchData(from: url)
        guard let text = String(data: data, encoding: .utf8) else {
            throw AppUpdaterError.invalidReleasePayload("Non-UTF8 response text.")
        }
        return text
    }

    public func downloadFile(from url: URL) async throws -> URL {
        guard AppUpdater.isAllowedGitHubHTTPSURL(url) else {
            throw AppUpdaterError.disallowedURL(url.absoluteString)
        }

        let request = makeRequest(url: url, accept: "application/octet-stream")
        let (tempURL, response) = try await session.download(for: request, delegate: redirectDelegate)
        try validateHTTPResponse(response, originalURL: url)

        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("scout-update-\(UUID().uuidString).zip")
        try FileManager.default.moveItem(at: tempURL, to: destination)
        return destination
    }

    private func fetchData(from url: URL) async throws -> Data {
        guard AppUpdater.isAllowedGitHubHTTPSURL(url) else {
            throw AppUpdaterError.disallowedURL(url.absoluteString)
        }

        let request = makeRequest(url: url, accept: "application/vnd.github+json")
        let (data, response) = try await session.data(for: request, delegate: redirectDelegate)
        try validateHTTPResponse(response, originalURL: url)
        return data
    }

    private func makeRequest(url: URL, accept: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        return request
    }

    private func validateHTTPResponse(_ response: URLResponse, originalURL: URL) throws {
        guard let http = response as? HTTPURLResponse else {
            throw AppUpdaterError.invalidReleasePayload("Unexpected response type.")
        }
        let finalURL = http.url ?? originalURL
        guard AppUpdater.isAllowedGitHubHTTPSURL(finalURL) else {
            throw AppUpdaterError.disallowedURL(finalURL.absoluteString)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw AppUpdaterError.httpError(statusCode: http.statusCode)
        }
    }
}

private final class RedirectValidatingDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let targetURL = request.url, AppUpdater.isAllowedGitHubHTTPSURL(targetURL) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

public struct LocalAppBundleUpdater: AppBundleUpdater, Sendable {
    public let expectedBundleID: String

    public init(expectedBundleID: String = AppUpdater.defaultExpectedBundleID) {
        self.expectedBundleID = expectedBundleID
    }

    public func install(
        zipURL: URL,
        expectedVersion: SemanticVersion,
        installedAppURL: URL,
        relaunch: Bool,
        onRequestTerminate: (@MainActor @Sendable () -> Void)?
    ) async throws {
        let task = Task.detached(priority: .userInitiated) {
            try performInstall(
                zipURL: zipURL,
                expectedVersion: expectedVersion,
                installedAppURL: installedAppURL,
                relaunch: relaunch
            )
        }
        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }

        if relaunch {
            await onRequestTerminate?()
        }
    }

    private func performInstall(
        zipURL: URL,
        expectedVersion: SemanticVersion,
        installedAppURL: URL,
        relaunch: Bool
    ) throws {
        let fm = FileManager.default
        guard installedAppURL.pathExtension == "app" else {
            throw AppUpdaterError.notBundledApp
        }

        let parentDir = installedAppURL.deletingLastPathComponent()
        guard fm.isWritableFile(atPath: parentDir.path) else {
            throw AppUpdaterError.installLocationNotWritable(parentDir.path)
        }

        let stageDir = fm.temporaryDirectory.appendingPathComponent("scout-extract-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stageDir, withIntermediateDirectories: true)
        defer {
            try? fm.removeItem(at: stageDir)
        }

        let dittoExtract = AppUpdater.runProcess("/usr/bin/ditto", arguments: ["-x", "-k", zipURL.path, stageDir.path])
        guard dittoExtract.exitCode == 0 else {
            throw AppUpdaterError.extractionFailed(dittoExtract.stderr.isEmpty ? "ditto failed" : dittoExtract.stderr)
        }

        let stagedAppURL = stageDir.appendingPathComponent("Scout.app", isDirectory: true)
        guard fm.fileExists(atPath: stagedAppURL.path) else {
            throw AppUpdaterError.invalidBundle("Archive does not contain Scout.app.")
        }

        let plistURL = stagedAppURL.appendingPathComponent("Contents/Info.plist")
        guard let plistData = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any]
        else {
            throw AppUpdaterError.invalidBundle("Missing or unreadable Info.plist.")
        }

        guard let candidateBundleID = plist["CFBundleIdentifier"] as? String else {
            throw AppUpdaterError.invalidBundle("Missing CFBundleIdentifier in Info.plist.")
        }

        guard let versionString = plist["CFBundleShortVersionString"] as? String,
              let candidateVersion = SemanticVersion(parsing: versionString),
              candidateVersion == expectedVersion
        else {
            throw AppUpdaterError.invalidBundle("Bundle version does not match \(expectedVersion.tagString).")
        }

        let verifyResult = AppUpdater.runProcess(
            "/usr/bin/codesign",
            arguments: ["--verify", "--deep", "--strict", stagedAppURL.path]
        )
        guard verifyResult.exitCode == 0 else {
            throw AppUpdaterError.signatureVerificationFailed(
                verifyResult.stderr.isEmpty ? "codesign verify failed" : verifyResult.stderr
            )
        }

        let installedSignature = AppUpdater.inspectBundleSignature(at: installedAppURL)
        let candidateSignature = AppUpdater.inspectBundleSignature(at: stagedAppURL)
        let decision = AppUpdater.evaluateCandidateSignature(
            installed: installedSignature,
            candidate: candidateSignature,
            candidateBundleID: candidateBundleID,
            expectedBundleID: expectedBundleID
        )

        switch decision {
        case .accept:
            break
        case .resignWithLocalCertificate(let certName):
            let resignResult = AppUpdater.runProcess(
                "/usr/bin/codesign",
                arguments: ["--force", "--deep", "--sign", certName, stagedAppURL.path]
            )
            guard resignResult.exitCode == 0 else {
                throw AppUpdaterError.resignFailed(resignResult.stderr.isEmpty ? "codesign failed" : resignResult.stderr)
            }
            let reverifyResult = AppUpdater.runProcess(
                "/usr/bin/codesign",
                arguments: ["--verify", "--deep", "--strict", stagedAppURL.path]
            )
            guard reverifyResult.exitCode == 0 else {
                throw AppUpdaterError.signatureVerificationFailed(
                    reverifyResult.stderr.isEmpty ? "post-resign verification failed" : reverifyResult.stderr
                )
            }
        case .reject(let reason):
            throw AppUpdaterError.signatureRejected(reason)
        }

        _ = AppUpdater.runProcess(
            "/usr/bin/xattr",
            arguments: ["-dr", "com.apple.quarantine", stagedAppURL.path]
        )

        try Task.checkCancellation()
        try AppUpdater.replaceBundleAtomically(installedAppURL: installedAppURL, stagedAppURL: stagedAppURL)

        if relaunch {
            try Self.spawnDetachedRelauncher(appURL: installedAppURL)
        }
    }

    private static func spawnDetachedRelauncher(appURL: URL) throws {
        let pid = String(ProcessInfo.processInfo.processIdentifier)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c",
            "while kill -0 \"$1\" 2>/dev/null; do sleep 0.1; done; open \"$2\"",
            "_",
            pid,
            appURL.path,
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }
}
