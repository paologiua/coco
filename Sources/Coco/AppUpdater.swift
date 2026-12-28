import AppKit
import CryptoKit
import Foundation

/// Semantic version (`major.minor.patch`) parsed from `CFBundleShortVersionString` or a
/// GitHub Release tag (e.g. `1.0.0`, `v1.1.0`, `1.0`).
struct AppVersion: Comparable, Equatable, Hashable, CustomStringConvertible, Sendable {
    let major: Int
    let minor: Int
    let patch: Int

    static let fallback = AppVersion(major: 1, minor: 0, patch: 0)

    var description: String { "\(major).\(minor).\(patch)" }

    init(major: Int, minor: Int, patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    init?(_ raw: String) {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed.removeFirst()
        }
        // Reject pre-release / build metadata tags so only stable releases match.
        guard !trimmed.isEmpty, !trimmed.contains("-"), !trimmed.contains("+") else { return nil }
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3 else { return nil }
        guard let major = Int(parts[0]), major >= 0,
              let minor = Int(parts[1]), minor >= 0
        else { return nil }
        let patch: Int
        if parts.count == 3 {
            guard let p = Int(parts[2]), p >= 0 else { return nil }
            patch = p
        } else {
            patch = 0
        }
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }
}

/// Metadata for an installable GitHub Release.
struct ReleaseInfo: Equatable, Sendable {
    let version: AppVersion
    let tagName: String
    let notes: String
    let htmlURL: URL
    let assetName: String
    let downloadURL: URL
    /// Optional lowercase hex SHA-256 digest (from GitHub's `asset.digest` field).
    let sha256Digest: String?

    private struct GitHubReleasePayload: Decodable {
        struct Asset: Decodable {
            let name: String
            let browserDownloadURL: URL
            let digest: String?

            enum CodingKeys: String, CodingKey {
                case name
                case browserDownloadURL = "browser_download_url"
                case digest
            }
        }

        let tagName: String
        let body: String?
        let htmlURL: URL
        let draft: Bool?
        let prerelease: Bool?
        let assets: [Asset]

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case body
            case htmlURL = "html_url"
            case draft
            case prerelease
            case assets
        }
    }

    static func parse(githubReleaseJSON data: Data) throws -> ReleaseInfo {
        let payload: GitHubReleasePayload
        do {
            payload = try JSONDecoder().decode(GitHubReleasePayload.self, from: data)
        } catch {
            throw UpdateError.invalidReleasePayload
        }
        if payload.draft == true || payload.prerelease == true {
            throw UpdateError.invalidReleasePayload
        }
        guard let version = AppVersion(payload.tagName) else {
            throw UpdateError.invalidReleasePayload
        }
        let zipAssets = payload.assets.filter { $0.name.lowercased().hasSuffix(".zip") }
        guard let asset = zipAssets.first(where: { $0.name.lowercased().contains("coco") })
                ?? zipAssets.first
        else {
            throw UpdateError.noZipAsset
        }

        let sha256: String?
        if let rawDigest = asset.digest?.trimmingCharacters(in: .whitespacesAndNewlines),
           rawDigest.lowercased().hasPrefix("sha256:") {
            let hex = String(rawDigest.dropFirst("sha256:".count)).lowercased()
            sha256 = hex.count == 64 ? hex : nil
        } else {
            sha256 = nil
        }

        return ReleaseInfo(version: version,
                           tagName: payload.tagName,
                           notes: (payload.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                           htmlURL: payload.htmlURL,
                           assetName: asset.name,
                           downloadURL: asset.browserDownloadURL,
                           sha256Digest: sha256)
    }
}

enum UpdateCheckResult: Equatable, Sendable {
    case upToDate(current: AppVersion)
    case updateAvailable(ReleaseInfo)
    case noReleasesPublished(current: AppVersion)
}

enum UpdateError: LocalizedError, Sendable {
    case invalidResponse
    case rateLimited
    case httpStatus(Int)
    case invalidReleasePayload
    case noZipAsset
    case checksumMismatch
    case extractionFailed
    case bundleNotFound
    case invalidBundleIdentifier(String)
    case invalidSignature
    case versionMismatch(found: String, expected: AppVersion)
    case notRunningFromAppBundle
    case destinationNotWritable(URL)

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "Could not read GitHub's response."
        case .rateLimited:
            return "GitHub rate limit reached. Try again later."
        case .httpStatus(let code):
            return "GitHub returned HTTP \(code)."
        case .invalidReleasePayload:
            return "The latest GitHub release metadata could not be read."
        case .noZipAsset:
            return "The latest release has no .zip app archive attached."
        case .checksumMismatch:
            return "The downloaded archive failed SHA-256 verification."
        case .extractionFailed:
            return "Could not unpack the downloaded update archive."
        case .bundleNotFound:
            return "No Coco.app bundle was found inside the downloaded archive."
        case .invalidBundleIdentifier(let found):
            return "Unexpected bundle identifier (\(found))."
        case .invalidSignature:
            return "The downloaded Coco.app failed signature verification."
        case .versionMismatch(let found, let expected):
            return "The downloaded Coco.app is version \(found), not \(expected)."
        case .notRunningFromAppBundle:
            return "Updates can only be installed when Coco is running as an .app bundle."
        case .destinationNotWritable(let url):
            return "Cannot replace \(url.path) — folder is not writable."
        }
    }
}

/// Native macOS updater backed by public GitHub Releases (`paologiua/coco`).
///
/// Zero third-party frameworks, compatible with ad-hoc and self-signed code:
/// - Queries `/releases/latest` over HTTPS via `URLSession`.
/// - Verifies SHA-256 (when provided by GitHub), `CFBundleIdentifier`, and `codesign --verify --strict`.
/// - Atomically swaps the running `.app` via a detached helper script with backup & rollback,
///   then relaunches the updated bundle.
@MainActor
final class AppUpdater {
    static let repository = "paologiua/coco"
    static let expectedBundleID = "com.paologiua.coco"
    static let latestReleaseURL = URL(string: "https://api.github.com/repos/paologiua/coco/releases/latest")!
    static let initialCheckDelay: TimeInterval = 15
    static let periodicCheckInterval: TimeInterval = 12 * 3600

    let currentVersion: AppVersion
    private(set) var isBusy = false
    /// Prevents nagging repeatedly in `.askBeforeUpdating` mode after the user clicks "Later".
    var skippedVersionThisSession: AppVersion?

    private var initialTimer: Timer?
    private var periodicTimer: Timer?
    /// The background check or download in flight, cancelled when the schedule stops.
    /// Updates the human asked for are not tracked here: changing the mode is no reason
    /// to abandon those.
    private var activeTask: Task<Void, Never>?
    /// A version whose install failed just before this launch, handed over by the swap
    /// script. Background checks leave it alone, or Coco would quit and retry forever.
    let failedVersion: AppVersion?
    nonisolated static let failedUpdateFlag = "--update-failed"

    init(bundle: Bundle = .main, arguments: [String] = CommandLine.arguments) {
        self.failedVersion = Self.failedVersion(in: arguments)
        let raw = bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        self.currentVersion = AppVersion(raw) ?? .fallback
    }

    // MARK: - Scheduling

    func configureSchedule(mode: UpdateMode,
                           onBackgroundCheck: @escaping @MainActor () -> Void) {
        stopSchedule()
        guard mode != .manual else { return }

        let initial = Timer(timeInterval: Self.initialCheckDelay, repeats: false) { _ in
            MainActor.assumeIsolated { onBackgroundCheck() }
        }
        RunLoop.main.add(initial, forMode: .common)
        initialTimer = initial

        let periodic = Timer(timeInterval: Self.periodicCheckInterval, repeats: true) { _ in
            MainActor.assumeIsolated { onBackgroundCheck() }
        }
        RunLoop.main.add(periodic, forMode: .common)
        periodicTimer = periodic
    }

    func trackBackgroundTask(_ task: Task<Void, Never>) { activeTask = task }

    nonisolated static func failedVersion(in arguments: [String]) -> AppVersion? {
        guard let flag = arguments.firstIndex(of: failedUpdateFlag),
              arguments.indices.contains(flag + 1) else { return nil }
        return AppVersion(arguments[flag + 1])
    }

    /// A zip holding a different version than its tag would be installed, still look
    /// outdated, and be installed again on every launch.
    nonisolated static func verifyVersion(_ found: String?, matches expected: AppVersion) throws {
        guard let found, AppVersion(found) == expected else {
            throw UpdateError.versionMismatch(found: found ?? "unknown", expected: expected)
        }
    }

    func stopSchedule() {
        initialTimer?.invalidate()
        initialTimer = nil
        periodicTimer?.invalidate()
        periodicTimer = nil
        activeTask?.cancel()
        activeTask = nil
    }

    // MARK: - Check

    func checkForUpdates() async throws -> UpdateCheckResult {
        isBusy = true
        defer { isBusy = false }

        var request = URLRequest(url: Self.latestReleaseURL)
        request.timeoutInterval = 15
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Coco/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw UpdateError.invalidResponse
        }
        switch http.statusCode {
        case 200:
            let release = try ReleaseInfo.parse(githubReleaseJSON: data)
            if release.version > currentVersion {
                return .updateAvailable(release)
            }
            return .upToDate(current: currentVersion)
        case 404:
            return .noReleasesPublished(current: currentVersion)
        case 403, 429:
            throw UpdateError.rateLimited
        default:
            throw UpdateError.httpStatus(http.statusCode)
        }
    }

    // MARK: - Download, Verify & Stage

    func downloadAndVerify(_ release: ReleaseInfo) async throws -> (appURL: URL, stagingDir: URL) {
        isBusy = true
        defer { isBusy = false }

        var request = URLRequest(url: release.downloadURL)
        request.timeoutInterval = 120
        request.setValue("Coco/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        let (downloadedTmp, response) = try await URLSession.shared.download(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw UpdateError.invalidResponse
        }

        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CocoUpdate-\(UUID().uuidString)", isDirectory: true)
        let zipURL = stagingDir.appendingPathComponent(release.assetName)
        let unpackDir = stagingDir.appendingPathComponent("unpacked", isDirectory: true)

        try FileManager.default.createDirectory(at: unpackDir, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: downloadedTmp, to: zipURL)

        let expectedDigest = release.sha256Digest
        let expectedBundleID = Self.expectedBundleID
        let expectedVersion = release.version

        do {
            let appURL = try await Task.detached(priority: .userInitiated) {
                if let expectedDigest {
                    let actual = try Self.sha256Hex(of: zipURL)
                    guard actual == expectedDigest else {
                        throw UpdateError.checksumMismatch
                    }
                }

                // Unpack with ditto so resource forks, permissions and symlinks stay intact.
                guard Self.runProcess("/usr/bin/ditto", ["-x", "-k", zipURL.path, unpackDir.path]) == 0 else {
                    throw UpdateError.extractionFailed
                }

                guard let extractedApp = Self.locateAppBundle(in: unpackDir) else {
                    throw UpdateError.bundleNotFound
                }

                guard let info = Bundle(url: extractedApp)?.infoDictionary,
                      let bundleID = info["CFBundleIdentifier"] as? String
                else {
                    throw UpdateError.invalidBundleIdentifier("missing")
                }
                guard bundleID == expectedBundleID else {
                    throw UpdateError.invalidBundleIdentifier(bundleID)
                }
                try Self.verifyVersion(info["CFBundleShortVersionString"] as? String,
                                       matches: expectedVersion)

                guard Self.isSignedByUs(extractedApp) else {
                    throw UpdateError.invalidSignature
                }

                return extractedApp
            }.value

            return (appURL, stagingDir)
        } catch {
            try? FileManager.default.removeItem(at: stagingDir)
            throw error
        }
    }

    // MARK: - Atomic Install & Relaunch

    /// Waits for Coco to quit, swaps the bundle and reopens her. Whatever goes wrong, the
    /// surviving bundle is reopened: she has already quit, and nothing else would bring
    /// her back.
    nonisolated static let swapScript = """
    PID="$1"
    TARGET="$2"
    NEW_APP="$3"
    STAGING="$4"
    VERSION="$5"
    BACKUP="${TARGET}.old"

    give_up() {
      rm -rf "$STAGING"
      open "$TARGET" --args \(failedUpdateFlag) "$VERSION"
      exit 1
    }

    # Wait up to 15s for the current process to finish shutting down.
    i=0
    while kill -0 "$PID" 2>/dev/null && [ "$i" -lt 75 ]; do
      sleep 0.2
      i=$((i + 1))
    done

    rm -rf "$BACKUP"
    mv "$TARGET" "$BACKUP" || give_up
    if ! mv "$NEW_APP" "$TARGET"; then
      rm -rf "$TARGET"
      mv "$BACKUP" "$TARGET"
      give_up
    fi

    rm -rf "$BACKUP" "$STAGING"
    open -n "$TARGET"
    """

    func installAndRelaunch(stagedApp: URL,
                            stagingDir: URL,
                            version: AppVersion,
                            beforeTerminate: () -> Void) throws {
        let targetApp = Bundle.main.bundleURL
        guard targetApp.pathExtension == "app" else {
            try? FileManager.default.removeItem(at: stagingDir)
            throw UpdateError.notRunningFromAppBundle
        }
        let parentDir = targetApp.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parentDir.path) else {
            try? FileManager.default.removeItem(at: stagingDir)
            throw UpdateError.destinationNotWritable(targetApp)
        }

        // Persist Coco's state right before terminating so nothing is lost across the restart.
        beforeTerminate()

        let pid = ProcessInfo.processInfo.processIdentifier
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = ["-c", Self.swapScript, "coco-updater",
                            String(pid), targetApp.path, stagedApp.path, stagingDir.path,
                            version.description]
        helper.standardInput = FileHandle.nullDevice
        helper.standardOutput = FileHandle.nullDevice
        helper.standardError = FileHandle.nullDevice
        try helper.run()

        NSApp.terminate(nil)
    }

    // MARK: - Helpers (nonisolated for background verification)

    nonisolated static func sha256Hex(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 65_536) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// SHA-1 of the certificate every release is signed with, the same as in `build-app.sh`.
    /// Whoever has this version accepts no other: a new certificate must first be let in by a
    /// release signed with this one.
    nonisolated static let signer = "3EDBB2BBB901C6108B3AF55844324993E63E9825"

    /// Intact, and signed by us. Intact alone is true of anybody's signature.
    nonisolated static func isSignedByUs(_ app: URL) -> Bool {
        runProcess("/usr/bin/codesign", ["--verify", "--strict",
                                         "-R=certificate leaf = H\"\(signer)\"", app.path]) == 0
    }

    nonisolated private static func runProcess(_ path: String, _ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        } catch {
            return -1
        }
    }

    nonisolated private static func locateAppBundle(in directory: URL) -> URL? {
        let fm = FileManager.default
        guard let top = try? fm.contentsOfDirectory(at: directory,
                                                    includingPropertiesForKeys: [.isDirectoryKey],
                                                    options: [.skipsHiddenFiles]) else { return nil }
        if let direct = top.first(where: { $0.lastPathComponent == "Coco.app" }) {
            return direct
        }
        if let anyApp = top.first(where: { $0.pathExtension == "app" }) {
            return anyApp
        }
        // Also support archives that wrap Coco.app inside one top-level folder.
        for item in top {
            if let nested = try? fm.contentsOfDirectory(at: item,
                                                        includingPropertiesForKeys: nil,
                                                        options: [.skipsHiddenFiles]),
               let found = nested.first(where: { $0.lastPathComponent == "Coco.app" || $0.pathExtension == "app" }) {
                return found
            }
        }
        return nil
    }
}
